"""1 s bar sources for the oracle updater.

``BarSource`` is the interface a live source (Binance ``kline_1s`` websocket, I2) plugs into: any iterable of
``Bar`` in strictly increasing ``ts``. G1 ships file sources only: Binance kline files (read-only) and the compact
aligned fixture format committed under ``test/fixtures/g1/``.
"""

from __future__ import annotations

import csv
import gzip
import io
import os
import zipfile
from dataclasses import dataclass
from typing import Iterable, Iterator, Protocol, TextIO

_MICROS_CUTOFF = 10**14  # Binance switched kline open times to microseconds on 2025-01-01; ms values are < 1e14


@dataclass(frozen=True)
class Bar:
    """One aligned second: ETHUSDT and USDCUSDT closes as exact decimal strings, observed at ``ts``."""

    ts: int
    eth_close: str
    usdc_close: str


class BarSource(Protocol):
    def __iter__(self) -> Iterator[Bar]: ...


def open_time_to_ts(open_time: int) -> int:
    """Kline open time (ms or µs) → observation second ``ts = open_s + 1`` (research convention)."""
    unit = 1_000_000 if open_time >= _MICROS_CUTOFF else 1_000
    return open_time // unit + 1


def _open_text(path: str) -> TextIO:
    if path.endswith(".zip"):
        zf = zipfile.ZipFile(path)
        names = [n for n in zf.namelist() if n.endswith(".csv")]
        if len(names) != 1:
            raise ValueError(f"{path}: expected one csv, found {names}")
        return io.TextIOWrapper(zf.open(names[0]), encoding="utf-8", newline="")
    if path.endswith(".gz"):
        return gzip.open(path, "rt", encoding="utf-8", newline="")
    return open(path, encoding="utf-8", newline="")


def read_kline_closes(path: str, start_ts: int | None = None, end_ts: int | None = None) -> Iterator[tuple[int, str]]:
    """(ts, close) from a Binance 1 s kline file, opened read-only.

    Accepts the consolidated ``<SYM>_1s_<from>_<to>.csv.gz`` (header, ``open_time_ms`` first, close in column 5) and
    the raw daily ``<SYM>-1s-<day>.zip`` (no header, open time in ms or µs, close in column 4). Rows with ``ts`` in
    ``[start_ts, end_ts)`` are yielded; reading stops at ``end_ts`` since the files are time-ordered.
    """
    with _open_text(path) as f:
        rows = csv.reader(f)
        first = next(rows, None)
        if first is None:
            return
        if first[0].isdigit():
            close_col, pending = 4, [first]
        else:
            close_col, pending = first.index("close"), []
        for row in _chain(pending, rows):
            ts = open_time_to_ts(int(row[0]))
            if start_ts is not None and ts < start_ts:
                continue
            if end_ts is not None and ts >= end_ts:
                return
            yield ts, row[close_col]


def _chain(a: list, b: Iterable) -> Iterator:
    yield from a
    yield from b


def align(eth: Iterable[tuple[int, str]], usdc: Iterable[tuple[int, str]], stats: dict | None = None) -> Iterator[Bar]:
    """Inner join of two time-ordered (ts, close) streams. Seconds present in only one stream are dropped and counted
    in ``stats['unmatched']``."""
    stats = stats if stats is not None else {}
    stats.setdefault("unmatched", 0)
    ei, ui = iter(eth), iter(usdc)
    e, u = next(ei, None), next(ui, None)
    while e is not None and u is not None:
        if e[0] == u[0]:
            yield Bar(e[0], e[1], u[1])
            e, u = next(ei, None), next(ui, None)
        elif e[0] < u[0]:
            stats["unmatched"] += 1
            e = next(ei, None)
        else:
            stats["unmatched"] += 1
            u = next(ui, None)
    stats["unmatched"] += sum(1 for _ in ei) + sum(1 for _ in ui) + (e is not None) + (u is not None)


class BinanceFileSource:
    """Replay source over Binance kline files (any mix of consolidated csv.gz and raw daily zips per symbol)."""

    def __init__(
        self,
        eth_files: list[str],
        usdc_files: list[str],
        start_ts: int | None = None,
        end_ts: int | None = None,
    ):
        self.eth_files, self.usdc_files = eth_files, usdc_files
        self.start_ts, self.end_ts = start_ts, end_ts
        self.stats: dict = {}

    @classmethod
    def raw_days(cls, raw_dir: str, days: list[str], start_ts: int | None = None, end_ts: int | None = None):
        """Daily zips ``<SYM>-1s-<YYYY-MM-DD>.zip`` from a Binance ``raw/`` folder."""

        def files(sym: str) -> list[str]:
            return [os.path.join(raw_dir, f"{sym}-1s-{d}.zip") for d in days]

        return cls(files("ETHUSDT"), files("USDCUSDT"), start_ts, end_ts)

    def _stream(self, files: list[str]) -> Iterator[tuple[int, str]]:
        for p in files:
            yield from read_kline_closes(p, self.start_ts, self.end_ts)

    def __iter__(self) -> Iterator[Bar]:
        return align(self._stream(self.eth_files), self._stream(self.usdc_files), self.stats)


FIXTURE_HEADER = ["ts", "eth_close", "usdc_close"]


class FixtureSource:
    """Aligned fixture file (``ts,eth_close,usdc_close``, optionally gzipped), as committed in ``test/fixtures/g1``."""

    def __init__(self, path: str, start_ts: int | None = None, end_ts: int | None = None):
        self.path, self.start_ts, self.end_ts = path, start_ts, end_ts

    def __iter__(self) -> Iterator[Bar]:
        with _open_text(self.path) as f:
            rows = csv.reader(f)
            if next(rows) != FIXTURE_HEADER:
                raise ValueError(f"{self.path}: bad header")
            for ts_s, e, u in rows:
                ts = int(ts_s)
                if self.start_ts is not None and ts < self.start_ts:
                    continue
                if self.end_ts is not None and ts >= self.end_ts:
                    return
                yield Bar(ts, e, u)


def write_fixture(bars: Iterable[Bar], path: str) -> int:
    """Write aligned bars in the fixture format (gzip if the path ends in .gz, fixed mtime for determinism)."""
    n = 0
    raw = open(path, "wb")
    stream = gzip.GzipFile(fileobj=raw, mode="wb", mtime=0, filename="") if path.endswith(".gz") else raw
    with raw, io.TextIOWrapper(stream, encoding="utf-8", newline="") as f:
        w = csv.writer(f, lineterminator="\n")
        w.writerow(FIXTURE_HEADER)
        for b in bars:
            w.writerow([b.ts, b.eth_close, b.usdc_close])
            n += 1
    return n
