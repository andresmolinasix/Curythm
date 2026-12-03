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


# --- bars and multi-day swap data (G1-dependent tests) ------------------------------------------------------------

import random
import zipfile

from keepers.oracle_updater.source import Bar


def make_bars(start_ts: int, n: int, seed: int = 1, price: float = 3000.0, jumps: dict | None = None, skip=()) -> list:
    """Aligned 1 s bars ``ts = start_ts .. start_ts + n - 1`` (skipping ``skip``): ETHUSDT a tick random walk with an
    occasional > 5 bps step; ``jumps`` = {ts: multiplier} forces large moves (e.g. the clamp). USDCUSDT near 1."""
    rnd = random.Random(seed)
    cents = int(round(price * 100))
    out = []
    jumps = jumps or {}
    skip = set(skip)
    for i in range(n):
        ts = start_ts + i
        r = rnd.random()
        if ts in jumps:
            cents = max(1, int(cents * jumps[ts]))
        elif r < 0.01:
            cents += rnd.choice([-1, 1]) * rnd.randint(200, 600)  # ~7–20 bps at $3,000: a move
        else:
            cents += rnd.randint(-30, 30)
        cents = max(cents, 100)
        if ts in skip:
            continue
        u = 100_000_000 + rnd.randint(-30, 30) * 1000
        out.append(Bar(ts, f"{cents // 100}.{cents % 100:02d}", f"{u // 10**8}.{u % 10**8:08d}"))
    return out


def day_swaps_fifth(day_start_ts: int, n: int, seed: int = 2, start_index: int = 0) -> list:
    """``n`` swaps spread over one day under the 0.2 s segment, with their block-within-second position."""
    rnd = random.Random(seed)
    secs = sorted(rnd.sample(range(day_start_ts, day_start_ts + 86_400), n))
    out, last = [], None
    for i, t in enumerate(secs):
        first = -((FIFTH_S_OFFSET - 1000 * t) // 200)
        b = first + rnd.randint(0, 4)
        li = 0 if b != last else out[-1].log_index + 1
        out.append(make_swap(b, li + rnd.randint(0, 3) if b != last else li, t, start_index + i))
        last = b
    return out


def write_binance_zip(path: str, bars: list, which: str) -> None:
    """A raw Binance daily zip (no header; open time in µs, close in column 4) holding the ETH or USDC closes."""
    rows = []
    for b in bars:
        close = b.eth_close if which == "eth" else b.usdc_close
        ot = (b.ts - 1) * 1_000_000
        rows.append(f"{ot},{close},{close},{close},{close},1.0,{ot + 999_999},1.0,1,0.5,0.5,0")
    with zipfile.ZipFile(path, "w", zipfile.ZIP_DEFLATED) as z:
        z.writestr(path.replace("\\", "/").rsplit("/", 1)[-1].replace(".zip", ".csv"), "\n".join(rows) + "\n")
