"""Day statistics for the lastMove spec (design/lastmove_spec.md §6 and §10): 1 s feed gaps and opposite-direction moves.

Usage: python -I test/reference/lastmove_day_stats.py <ETHUSDT-1s-YYYY-MM-DD.zip> [...] [--window 12] [--move-bps 5]

Reads one Binance daily kline zip at a time, streaming line by line (never the whole file in memory). Open times are in
microseconds (Binance spot since 2025) or milliseconds; ts = bar-close second = open // 1 s + 1 (c1). Returns use the
normative float64 rule (spec §3) against the previous bar RECEIVED (gap rule (a), owner decision 2026-12-03).

Reports per day:
- gaps: number of missing-second runs and their length distribution (1, 2-5, 6-60, > 60 s; max);
- moves (signal events, |r| > MOVE_BPS) and opposite-direction pairs within W:
  * overwritten: a move followed by an opposite-direction move within W of it (the single lastMove record then
    loses the first direction while it is still within W);
  * any_opposite: moves that have an opposite-direction move within W before OR after them.
"""
import argparse
import math
import zipfile

import numpy as np


def bars(path):
    with zipfile.ZipFile(path) as z:
        with z.open(z.namelist()[0]) as f:
            for raw in f:
                parts = raw.split(b",", 5)
                if not parts[0][:1].isdigit():
                    continue  # header line, if any
                t = int(parts[0])
                sec = t // 1_000_000 if t > 10**14 else t // 1_000
                yield sec + 1, parts[4].decode()


def stats(path, window, move_bps):
    thr = move_bps / 1e4
    prev_ts = prev_close = None
    gaps = []
    moves = []  # (ts, direction)
    n = 0
    for ts, close in bars(path):
        n += 1
        if prev_ts is not None:
            if ts - prev_ts > 1:
                gaps.append(ts - prev_ts - 1)
            r = float(np.log(np.float64(float(close)) / np.float64(float(prev_close))))
            if abs(r) > thr:
                moves.append((ts, 1 if r > 0 else -1, math.ceil(abs(r) * 1e4)))
        prev_ts, prev_close = ts, close

    overwritten = sum(
        1 for (t0, d0, _), (t1, d1, _) in zip(moves, moves[1:]) if d1 != d0 and t1 - t0 <= window
    )
    any_opp = 0
    j0 = 0
    for i, (t, d, _) in enumerate(moves):
        while moves[j0][0] < t - window:
            j0 += 1
        k = j0
        found = False
        while k < len(moves) and moves[k][0] <= t + window:
            if k != i and moves[k][1] != d:
                found = True
                break
            k += 1
        any_opp += found

    def bucket(lo, hi):
        return sum(1 for g in gaps if lo <= g <= hi)

    return {
        "bars": n,
        "gap_runs": len(gaps),
        "missing_seconds": sum(gaps),
        "gaps_1": bucket(1, 1),
        "gaps_2_5": bucket(2, 5),
        "gaps_6_60": bucket(6, 60),
        "gaps_gt_60": bucket(61, 10**9),
        "gap_max": max(gaps) if gaps else 0,
        "moves": len(moves),
        "overwritten_within_W": overwritten,
        "any_opposite_within_W": any_opp,
    }


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("zips", nargs="+")
    ap.add_argument("--window", type=int, default=12)
    ap.add_argument("--move-bps", type=float, default=5.0)
    a = ap.parse_args()
    for p in a.zips:
        s = stats(p, a.window, a.move_bps)
        m = max(s["moves"], 1)
        print(p.replace("\\", "/").split("/")[-1], s,
              f"overwritten share {s['overwritten_within_W'] / m:.2%}, any-opposite share {s['any_opposite_within_W'] / m:.2%}")


if __name__ == "__main__":
    main()
