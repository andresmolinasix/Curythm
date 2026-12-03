"""Synthetic swap Parquet files and block timelines for the tests."""

from __future__ import annotations

import datetime as dt

import pyarrow as pa
import pyarrow.parquet as pq

from replay.exporter.swaps import Swap

T0 = 1_793_836_800  # 2026-11-05 00:00:00 UTC
TWO_S_OFFSET = 1_686_789_347_000  # Base 2 s segment (ts = 2·block + 1,686,789,347)
FIFTH_S_OFFSET = 1_783_190_375_600  # Base 0.2 s segment after 2026-11-05 18:00:01


def ts_2s(block: int) -> int:
    return (2000 * block + TWO_S_OFFSET) // 1000


def ts_fifth(block: int) -> int:
    return (200 * block + FIFTH_S_OFFSET) // 1000


def make_swap(block: int, log_index: int, ts: int, i: int = 0) -> Swap:
    return Swap(
        block=block,
        log_index=log_index,
        ts=ts,
        tx_hash="0x" + f"{block:032x}{log_index:032x}",
        sender="0x" + f"{(i % 7) + 1:040x}",
        amount0=(-1) ** i * (10**15 + i),
        amount1=(-1) ** (i + 1) * (3 * 10**6 + i),
        sqrt_price_x96=4_504_256_496_573_982_523_333_829 + i,
        liquidity=1_873_079_620_030 + i,
        tick=-195_512 + (i % 5),
        fee=3000,
    )


def write_parquet(path: str, swaps: list[Swap], row_group_size: int | None = None, int_ts: bool = False) -> None:
    ts_col = (
        pa.array([s.ts for s in swaps], pa.int64())
        if int_ts
        else pa.array(
            [dt.datetime.fromtimestamp(s.ts, dt.timezone.utc) for s in swaps], pa.timestamp("ns", tz="UTC")
        )
    )
    t = pa.table(
        {
            "block": pa.array([s.block for s in swaps], pa.int64()),
            "log_index": pa.array([s.log_index for s in swaps], pa.int64()),
            "tx_hash": [s.tx_hash for s in swaps],
            "timestamp": ts_col,
            "sender": [s.sender for s in swaps],
            "amount0": [str(s.amount0) for s in swaps],
            "amount1": [str(s.amount1) for s in swaps],
            "amount_eth": pa.array([s.amount0 / 1e18 for s in swaps], pa.float64()),
            "sqrt_price_x96": [str(s.sqrt_price_x96) for s in swaps],
            "liquidity": [str(s.liquidity) for s in swaps],
            "tick": pa.array([s.tick for s in swaps], pa.int64()),
            "fee": pa.array([s.fee for s in swaps], pa.int64()),
        }
    )
    pq.write_table(t, path, row_group_size=row_group_size or max(len(swaps), 1))


def swaps_2s(first_block: int, n: int, step: int = 3, per_block: int = 1) -> list[Swap]:
    out, i = [], 0
    for k in range(n):
        b = first_block + k * step
        for j in range(per_block):
            out.append(make_swap(b, 10 + j, ts_2s(b), i))
            i += 1
    return out
