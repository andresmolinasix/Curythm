"""Stream the swaps of ``[start_ts, end_ts)`` from a swap Parquet file in one forward pass.

The file is never loaded whole. Row groups whose ``timestamp`` statistics lie outside the range are not read at all.
Inside a row group, rows are decoded in batches of ``batch_size``. Batches that end before ``start_ts`` are dropped,
and the scan stops at the first batch that starts at or after ``end_ts``, so peak memory is bounded by one batch of
the selected columns, whatever the file size. A file with a single row group (base_030 has one 641k-row group) is
therefore read from its start up to the end of the range, never further, and never held in memory.

The file must be ordered by ``(block, log_index)`` with non-decreasing timestamps (as the research export writes
it). Both are checked on every row scanned, and a violation raises: an unordered file would make the early stop
silently drop swaps.
"""

from __future__ import annotations

import io
import os
from dataclasses import dataclass, field
from typing import Iterator

import pyarrow as pa
import pyarrow.compute as pc
import pyarrow.parquet as pq

SWAP_COLUMNS = (
    "block",
    "log_index",
    "timestamp",
    "tx_hash",
    "sender",
    "amount0",
    "amount1",
    "sqrt_price_x96",
    "liquidity",
    "tick",
    "fee",
)

_UNIT_PER_SECOND = {"s": 1, "ms": 10**3, "us": 10**6, "ns": 10**9}


@dataclass(frozen=True)
class Swap:
    """One historical swap, as the v4 ``Swap`` event and the block recorded it. Amounts are the pool's raw signed
    deltas (token0 = ETH, 18 decimals; token1 = USDC, 6 decimals); ``sqrt_price_x96``, ``liquidity`` and ``tick`` are
    the pool state after the swap; ``fee`` is the event fee in pips."""

    block: int
    log_index: int
    ts: int
    tx_hash: str
    sender: str
    amount0: int
    amount1: int
    sqrt_price_x96: int
    liquidity: int
    tick: int
    fee: int


class CountingFile(io.RawIOBase):
    """Read-only binary file that counts what is read from disk: ``bytes_read`` (total I/O, re-reads included: the
    Parquet reader reads the footer more than once) and ``distinct_bytes`` (size of the union of the byte ranges
    read, i.e. how much of the file was touched)."""

    def __init__(self, path: str):
        super().__init__()
        self._f = open(path, "rb")  # noqa: SIM115 - closed in close()
        self.bytes_read = 0
        self._ranges: list[list[int]] = []  # sorted, disjoint [start, end)

    def readable(self) -> bool:
        return True

    def seekable(self) -> bool:
        return True

    def readinto(self, b) -> int:
        pos = self._f.tell()
        n = self._f.readinto(b)
        if n:
            self.bytes_read += n
            self._add(pos, pos + n)
        return n

    def _add(self, a: int, z: int) -> None:
        merged: list[list[int]] = []
        for s, e in sorted(self._ranges + [[a, z]]):
            if merged and s <= merged[-1][1]:
                merged[-1][1] = max(merged[-1][1], e)
            else:
                merged.append([s, e])
        self._ranges = merged

    @property
    def distinct_bytes(self) -> int:
        return sum(e - s for s, e in self._ranges)

    def seek(self, offset: int, whence: int = io.SEEK_SET) -> int:
        return self._f.seek(offset, whence)

    def tell(self) -> int:
        return self._f.tell()

    def close(self) -> None:
        if not self.closed:
            self._f.close()
        super().close()


@dataclass
class StreamStats:
    """What a scan touched: used by the manifest and by the streaming tests."""

    file_bytes: int = 0
    row_groups_total: int = 0
    row_groups_read: int = 0
    batches: int = 0
    max_batch_rows: int = 0
    rows_scanned: int = 0
    rows_kept: int = 0
    stopped_early: bool = False
    bytes_read: int = 0  # total I/O, re-reads included
    distinct_bytes: int = 0  # bytes of the file touched at least once
    row_groups_skipped: list = field(default_factory=list)


def _ts_seconds(col: pa.ChunkedArray | pa.Array) -> pa.Array:
    """Timestamp column (Arrow timestamp of any unit, or integer seconds) → int64 seconds (floor)."""
    t = col.type
    if pa.types.is_timestamp(t):
        ints = pc.cast(col, pa.int64())
        div = _UNIT_PER_SECOND[t.unit]
    elif pa.types.is_integer(t):
        ints, div = pc.cast(col, pa.int64()), 1
    else:
        raise TypeError(f"unsupported timestamp column type {t}")
    if pc.min(ints).as_py() < 0:
        raise ValueError("negative timestamp")
    # Arrow's integer divide truncates toward zero, which is the floor for non-negative values.
    return ints if div == 1 else pc.divide(ints, div)


def _stat_seconds(v) -> int:
    """A row-group statistics value (datetime or int seconds) → int seconds (floor)."""
    if hasattr(v, "timestamp"):
        return int(v.timestamp() // 1)
    return int(v)


class SwapStream:
    """Iterate the swaps with ``start_ts <= ts < end_ts`` in file order. ``stats`` is filled while iterating; read
    ``stats.bytes_read`` (or ``bytes_read``) at any point to attribute disk reads to the day being produced."""

    def __init__(
        self,
        path: str,
        start_ts: int,
        end_ts: int,
        batch_size: int = 8192,
        columns=SWAP_COLUMNS,
        buffer_size: int = 1 << 20,
    ):
        if end_ts <= start_ts:
            raise ValueError("empty range")
        if batch_size <= 0:
            raise ValueError("batch_size must be > 0")
        self.path = path
        self.start_ts, self.end_ts = start_ts, end_ts
        self.batch_size = batch_size
        self.columns = list(columns)
        self.buffer_size = buffer_size
        self.stats = StreamStats(file_bytes=os.path.getsize(path))
        self._file: CountingFile | None = None

    @property
    def bytes_read(self) -> int:
        """Total I/O so far (live while iterating)."""
        return self._file.bytes_read if self._file is not None and not self._file.closed else self.stats.bytes_read

    @property
    def distinct_bytes(self) -> int:
        """Bytes of the file touched so far (live while iterating)."""
        f = self._file
        return f.distinct_bytes if f is not None and not f.closed else self.stats.distinct_bytes

    def _row_groups(self, pf: pq.ParquetFile) -> list[int]:
        md = pf.metadata
        ts_idx = pf.schema_arrow.get_field_index("timestamp")
        keep = []
        for i in range(md.num_row_groups):
            st = md.row_group(i).column(ts_idx).statistics
            if st is None or not st.has_min_max:
                keep.append(i)  # no statistics: must read it
                continue
            lo, hi = _stat_seconds(st.min), _stat_seconds(st.max)
            if hi < self.start_ts or lo >= self.end_ts:
                self.stats.row_groups_skipped.append(i)
            else:
                keep.append(i)
        return keep

    def __iter__(self) -> Iterator[Swap]:
        self._file = CountingFile(self.path)
        try:
            pf = pq.ParquetFile(self._file, pre_buffer=False, buffer_size=self.buffer_size)
            self.stats.row_groups_total = pf.metadata.num_row_groups
            groups = self._row_groups(pf)
            self.stats.row_groups_read = len(groups)
            if not groups:
                return
            prev_ts: int | None = None
            prev_key: tuple[int, int] | None = None
            for batch in pf.iter_batches(batch_size=self.batch_size, row_groups=groups, columns=self.columns):
                n = batch.num_rows
                if n == 0:
                    continue
                self.stats.batches += 1
                self.stats.max_batch_rows = max(self.stats.max_batch_rows, n)
                self.stats.rows_scanned += n
                ts = _ts_seconds(batch.column("timestamp"))
                first, last = ts[0].as_py(), ts[n - 1].as_py()
                if n > 1 and not pc.all(pc.greater_equal(ts.slice(1), ts.slice(0, n - 1))).as_py():
                    raise ValueError(f"{self.path}: timestamps decrease inside a batch")
                if prev_ts is not None and first < prev_ts:
                    raise ValueError(f"{self.path}: timestamps decrease across batches ({first} after {prev_ts})")
                prev_ts = last
                if first >= self.end_ts:
                    self.stats.stopped_early = True
                    break
                if last < self.start_ts:
                    continue
                mask = pc.and_(pc.greater_equal(ts, self.start_ts), pc.less(ts, self.end_ts))
                sel = batch.filter(mask)
                ts_sel = ts.filter(mask).to_pylist()
                for row, t in zip(sel.to_pylist(), ts_sel):
                    key = (row["block"], row["log_index"])
                    if prev_key is not None and key <= prev_key:
                        raise ValueError(f"{self.path}: (block, log_index) not increasing: {key} after {prev_key}")
                    prev_key = key
                    self.stats.rows_kept += 1
                    yield Swap(
                        block=int(row["block"]),
                        log_index=int(row["log_index"]),
                        ts=int(t),
                        tx_hash=str(row["tx_hash"]),
                        sender=str(row["sender"]).lower(),
                        amount0=int(row["amount0"]),
                        amount1=int(row["amount1"]),
                        sqrt_price_x96=int(row["sqrt_price_x96"]),
                        liquidity=int(row["liquidity"]),
                        tick=int(row["tick"]),
                        fee=int(row["fee"]),
                    )
                if last >= self.end_ts:
                    self.stats.stopped_early = True
                    break
        finally:
            self.stats.bytes_read = self._file.bytes_read
            self.stats.distinct_bytes = self._file.distinct_bytes
            self._file.close()
