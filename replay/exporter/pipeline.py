"""Export a contiguous range of UTC days in one process (one forward pass over the swaps and the bars), optionally
continuing from the previous day's checkpoint. For real runs the CLI starts one process per day and chains them
through the checkpoint; the result is byte-identical to a single multi-day process (tested).

Per day ``D`` (``[ds, de)``):

1. swaps with ``ds ≤ ts < de`` (``SwapStream``; fail loudly on a day without swaps unless allowed);
2. block-time segments fitted on them, with the previous day's last segment as prior; every swap checked;
3. bars with bar-close second in ``[ds, de)`` fed to G1 (``OracleFeed``); the updates are placed with the latency
   and the day's timeline; those whose block falls on or after ``de`` are carried to the next day;
4. merged with the tie rule and written to ``events-<D>.jsonl.gz`` (and JSON chunks if asked);
5. the checkpoint ``state-after-<D>.json`` and the day's manifest entry.

The first day of a run without a checkpoint warms the reference with the ``WINDOW`` bars before ``ds`` (from the
previous day's Binance file) and starts with a ``first`` push.
"""

from __future__ import annotations

import os
import platform
import subprocess
import time
from dataclasses import dataclass
from typing import Iterable, Iterator

import pyarrow as pa

from keepers.oracle_updater.reference import WINDOW
from keepers.oracle_updater.source import Bar, BinanceFileSource

from . import FORMAT_VERSION
from . import checkpoint as ckpt
from . import manifest as mf
from .blocks import Segment, Timeline, fit
from .events import OracleUpdate, merge, place, resolve_tie
from .gaps import GapCounter
from .memory import DayMemory
from .oracle import OracleFeed, policy_settings
from .swaps import SwapStream
from .writer import write_chunks, write_day

DAY_S = mf.DAY_S


@dataclass(frozen=True)
class Config:
    pool: str
    swaps_path: str
    binance_raw_dir: str | None  # daily zips <SYM>-1s-<day>.zip; None when bars are given directly (tests)
    out_dir: str
    latency_s: int = 1
    tie_rule: str = "auto"
    deviation_bps: float | None = 10.0
    heartbeat_s: int = 300
    keep_fresh_s: int = 0
    json_chunk: int | None = None
    batch_size: int = 8192
    allow_empty_days: bool = False
    trace_python: bool = True

    def settings(self) -> dict:
        """Everything that changes the events (and the checkpoint compatibility)."""
        return {
            **policy_settings(self.deviation_bps, self.heartbeat_s, self.keep_fresh_s),
            "latency_s": self.latency_s,
            "pool": self.pool,
            "tie_resolved": resolve_tie(self.tie_rule, self.latency_s),
            "tie_rule": self.tie_rule,
        }


class _Peek:
    """Iterator with one-item lookahead, to split a time-ordered stream by day."""

    def __init__(self, it: Iterable):
        self._it = iter(it)
        self._buf: list = []

    def peek(self):
        if not self._buf:
            try:
                self._buf.append(next(self._it))
            except StopIteration:
                return None
        return self._buf[0]

    def take_until(self, key, end: int) -> Iterator:
        while (x := self.peek()) is not None and key(x) < end:
            self._buf.pop()
            yield x


def _upd_to_json(u: OracleUpdate) -> list:
    return [u.timestamp, u.price, u.sqrt_price_x96, list(u.last_move), u.reason]


def _upd_from_json(x: list) -> OracleUpdate:
    return OracleUpdate(x[0], x[1], x[2], tuple(x[3]), x[4])


def _git_commit() -> str | None:
    try:
        r = subprocess.run(
            ["git", "rev-parse", "HEAD"],
            capture_output=True,
            text=True,
            check=True,
            cwd=os.path.dirname(os.path.abspath(__file__)),
        )
        return r.stdout.strip()
    except Exception:  # pragma: no cover - no git
        return None


def binance_files(raw_dir: str, days: list[str]) -> tuple[list[str], list[str]]:
    """Zips needed for bars with close second in the given days: the day before the first (its last bar closes at
    the first midnight, and its tail warms up the reference) plus every day of the range."""
    prev = mf.day_of(mf.day_start(days[0]) - DAY_S)
    src = BinanceFileSource.raw_days(raw_dir, [prev] + days)
    return src.eth_files, src.usdc_files


def export(
    cfg: Config,
    days: list[str],
    state_ref: dict | None = None,
    bars: Iterable[Bar] | None = None,
    window: tuple[int, int] | None = None,
) -> dict:
    """Export ``days`` (contiguous). ``state_ref`` = the previous day's ``state_out`` (from its manifest), loaded from
    ``cfg.out_dir`` and verified. ``bars`` overrides the Binance files (tests). Returns this run's manifest, also
    written to ``manifest-<first>_<last>.json`` in ``cfg.out_dir``. ``window = (start_ts, end_ts)`` restricts a
    single day to a sub-range (the committed CI-hour fixture); bars before ``start_ts`` then only warm up."""
    if days != mf.days_between(days[0], days[-1]):
        raise ValueError("days must be contiguous")
    os.makedirs(cfg.out_dir, exist_ok=True)
    settings = cfg.settings()
    tie = settings["tie_resolved"]
    first_ds, last_de = mf.day_start(days[0]), mf.day_start(days[-1]) + DAY_S
    if window is not None:
        if len(days) != 1 or not (first_ds <= window[0] < window[1] <= last_de):
            raise ValueError("a window must lie inside a single day")
        first_ds, last_de = window

    sources = [mf.source_entry(cfg.swaps_path, "swaps")]
    if bars is None:
        if cfg.binance_raw_dir is None:
            raise ValueError("binance_raw_dir or bars required")
        eth_files, usdc_files = binance_files(cfg.binance_raw_dir, days)
        for p in eth_files:
            if not os.path.isfile(p):
                raise FileNotFoundError(f"missing Binance day file {p}")
        for p in usdc_files:
            if not os.path.isfile(p):
                raise FileNotFoundError(f"missing Binance day file {p}")
        sources += [mf.source_entry(p, "binance_ethusdt") for p in eth_files]
        sources += [mf.source_entry(p, "binance_usdcusdt") for p in usdc_files]
        bar_src = BinanceFileSource(eth_files, usdc_files, first_ds - DAY_S, last_de)
        bars = bar_src
    else:
        bar_src = None
    man = mf.new(cfg.pool, settings, sources)
    man["run"] = {
        "git_commit": _git_commit(),
        "python": platform.python_version(),
        "pyarrow": pa.__version__,
        "format_version": FORMAT_VERSION,
    }

    # State: from the checkpoint, or a fresh start that warms up on the bars before the first day.
    gaps = GapCounter()
    if state_ref is not None:
        st = ckpt.load(cfg.out_dir, state_ref, settings)
        if st["next_day"] != days[0]:
            raise ValueError(f"checkpoint continues {st['next_day']}, not {days[0]}")
        feed = OracleFeed.restore(st)
        pending = [_upd_from_json(x) for x in st["pending_updates"]]
        prior = Segment(**st["segment"]) if st["segment"] else None
        gaps.prev_ts = st["gap_counter"]["prev_ts"]
        resume_after = feed.bars[-1].ts if feed.bars else None
    else:
        feed = OracleFeed(cfg.deviation_bps, cfg.heartbeat_s, cfg.keep_fresh_s)
        pending, prior, resume_after = [], None, None

    swap_stream = SwapStream(cfg.swaps_path, first_ds, last_de, batch_size=cfg.batch_size)
    swaps_it = _Peek(swap_stream)
    bars_it = _Peek(b for b in bars if resume_after is None or b.ts > resume_after)
    # Warm-up (fresh start only): bars before the first day.
    for b in bars_it.take_until(lambda b: b.ts, first_ds):
        if state_ref is None:
            feed.warm(b)
            gaps.prev_ts = b.ts

    prev_read = prev_distinct = prev_unmatched = 0
    for day in days:
        ds, de = (first_ds, last_de) if window is not None else (mf.day_start(day), mf.day_start(day) + DAY_S)
        mem = DayMemory(cfg.trace_python)
        mem.start()
        t0 = time.perf_counter()
        feed.reset_day_counts()
        gaps.reset_counts()

        day_swaps = list(swaps_it.take_until(lambda s: s.ts, de))
        mem.sample()
        if not day_swaps and not cfg.allow_empty_days:
            raise ValueError(f"no swaps on {day} in {cfg.swaps_path} (missing day?)")
        segs = fit([(s.block, s.ts) for s in day_swaps], prior=prior)
        if not segs:
            raise ValueError(f"no block-time segment for {day}")
        tl = Timeline(segs)

        new_updates: list[OracleUpdate] = []
        for i, b in enumerate(bars_it.take_until(lambda b: b.ts, de)):
            gaps.feed(b.ts)
            u = feed.push(b)
            if u is not None:
                new_updates.append(u)
            if i % 4096 == 0:
                mem.sample()
        if feed.day["bars"] == 0:
            raise ValueError(f"no Binance bars on {day} (missing day?)")

        carried_in = len(pending)
        placed = place(pending + new_updates, tl, cfg.latency_s)
        keep_idx = [i for i, e in enumerate(placed) if e["ts"] < de]
        out_idx = [i for i, e in enumerate(placed) if e["ts"] >= de]
        if keep_idx and out_idx and keep_idx[-1] > out_idx[0]:
            raise AssertionError("carried updates must be the latest ones")
        all_updates = pending + new_updates
        pending = [all_updates[i] for i in out_idx]
        placed_today = [placed[i] for i in keep_idx]
        for e in placed_today:
            if e["ts"] < ds:
                raise AssertionError(f"update placed before its day: block ts {e['ts']} < {ds}")
        evs = merge(placed_today, day_swaps, tl, tie)
        mem.sample()

        day_file, n_ev = write_day(evs, cfg.out_dir, day)
        chunks = write_chunks(evs, cfg.out_dir, day, cfg.json_chunk) if cfg.json_chunk else []
        n_upd = sum(1 for e in evs if e["kind"] == "oracleUpdate")
        uncertain = sum(1 for e in placed_today if tl.in_uncertain_window(e["block"]))

        prior = segs[-1]
        state = {
            **feed.snapshot(),
            "gap_counter": {"prev_ts": gaps.prev_ts},
            "next_day": mf.day_of(mf.day_start(day) + DAY_S),
            "pending_updates": [_upd_to_json(u) for u in pending],
            "segment": prior.to_json(),
            "settings": settings,
            "version": ckpt.STATE_VERSION,
        }
        state_out = ckpt.save(state, cfg.out_dir, day)

        read_now = swap_stream.bytes_read
        distinct_now = swap_stream.distinct_bytes
        entry = {
            "day": day,
            **mf.weekday(day),
            "bars": feed.day["bars"],
            "block_time": {
                "segments": [s.to_json() for s in segs],
                "updates_in_uncertain_window": uncertain,
            },
            "clamped_alerts": feed.day["clamped"],
            "events": {"oracleUpdate": n_upd, "swap": len(day_swaps), "total": n_ev},
            "gaps": gaps.to_json(),
            "moves": feed.day["moves"],
            "outputs": {"chunks": [c.to_json() for c in chunks], "events": day_file.to_json()},
            "push_reasons": dict(feed.day["reasons"]),
            "state_in": state_ref if day == days[0] else man["days"][-1]["state_out"],
            "state_out": state_out.to_json(),
            "swaps_scan": {
                "bytes_scanned": read_now - prev_read,
                "distinct_bytes_new": distinct_now - prev_distinct,
                "file_bytes": swap_stream.stats.file_bytes,
            },
            "updates_carried_in": carried_in,
            "updates_carried_out": len(pending),
            "run": {"memory": mem.finish(), "seconds": round(time.perf_counter() - t0, 3)},
        }
        if window is not None:
            entry["window"] = [ds, de]
        if bar_src is not None:
            unmatched = bar_src.stats.get("unmatched", 0)
            entry["unmatched_seconds"] = unmatched - prev_unmatched
            prev_unmatched = unmatched
        prev_read, prev_distinct = read_now, distinct_now
        man["days"].append(entry)

    man["block_time"] = block_time_summary(man["days"])
    mf.write(man, os.path.join(cfg.out_dir, f"manifest-{days[0]}_{days[-1]}.json"))
    return man


def block_time_summary(days: list[dict]) -> dict:
    """Distinct segments over the days, and the derived switch blocks (flagged, with their uncertain window)."""
    segs, seen = [], set()
    for d in days:
        for s in d["block_time"]["segments"]:
            k = (s["period_ms"], s["offset_ms"])
            if k not in seen:
                seen.add(k)
                segs.append({"offset_ms": s["offset_ms"], "period_ms": s["period_ms"], "first_day": d["day"]})
    switches = []
    for d in days:
        for s in d["block_time"]["segments"]:
            if s["switch_block_derived"] and all(x["switch_block"] != s["start_block"] for x in switches):
                switches.append(
                    {
                        "day": d["day"],
                        "switch_block": s["start_block"],
                        "switch_block_derived": True,
                        "uncertain_window_exclusive": [s["uncertain_from_block"], s["uncertain_to_block"]],
                        "period_ms_after": s["period_ms"],
                    }
                )
    return {"segments": segs, "switches": switches}
