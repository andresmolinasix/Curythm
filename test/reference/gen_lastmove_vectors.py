"""Generate test/fixtures/a2/lastmove_vectors.json: edge-case vectors for the lastMove rule (design/lastmove_spec.md).

Usage: python -I test/reference/gen_lastmove_vectors.py test/fixtures/a2/lastmove_vectors.json

Two definitions are computed for every bar and asserted equal:
- NORMATIVE (float64, bit for bit as research c1_reference.py): r = np.log(close / prev) on float64 closes,
  move iff |r| > MOVE_BPS / 1e4, direction = sign(r), sizeBps = ceil(|r| * 1e4).
- EXACT (Decimal, 50 digits): the same rule in exact arithmetic.
The expected values written to the JSON are the normative ones. This script is a check of the vectors, not a production
path: the updater (G1), the replay (H1) and the monitor (G4) use keepers/oracle_updater/reference.py.

Gaps in the 1 s grid follow rule (a) (owner decision 2026-12-03, spec §6): the return across a gap counts.
"""
import json
import math
import sys
from decimal import Decimal, getcontext

import numpy as np

getcontext().prec = 50

MOVE_BPS = 5.0
THRESHOLD = MOVE_BPS / 1e4  # the float the research compares against
UINT16_MAX = 65535
T0 = 1_800_000_000  # first bar-close second of every vector


def normative(prev: str, close: str):
    r = float(np.log(np.float64(float(close)) / np.float64(float(prev))))
    if not abs(r) > THRESHOLD:
        return None
    size = math.ceil(abs(r) * 1e4)
    return (1 if r > 0 else -1, size)


def exact(prev: str, close: str):
    r = (Decimal(close) / Decimal(prev)).ln()
    if not abs(r) > Decimal(5) / Decimal(10_000):
        return None
    size = int((abs(r) * 10_000).to_integral_value(rounding="ROUND_CEILING"))
    return (1 if r > 0 else -1, size)


def build(name: str, description: str, closes: list[str], offsets: list[int] | None = None) -> dict:
    """`offsets[i]` is bar i's second relative to T0 (default i: a complete grid). A jump > 1 is a gap: the return is
    taken against the previous bar received (gap rule (a), owner decision 2026-12-03)."""
    offsets = offsets if offsets is not None else list(range(len(closes)))
    bars = []
    last = {"timestamp": 0, "direction": 0, "sizeBps": 0}
    for i, c in enumerate(closes):
        ts = T0 + offsets[i]
        move = False
        rBps = None
        if i > 0:
            n, e = normative(closes[i - 1], c), exact(closes[i - 1], c)
            assert n == e, f"{name} bar {i}: float {n} != exact {e}"
            rBps = float(np.log(np.float64(float(c)) / np.float64(float(closes[i - 1])))) * 1e4
            if n is not None:
                move = True
                d, size = n
                clamped = size > UINT16_MAX
                last = {"timestamp": ts, "direction": d, "sizeBps": min(size, UINT16_MAX)}
                if clamped:
                    last["clampedFrom"] = size
        bars.append({"ts": ts, "close": c, "returnBps": None if rBps is None else round(rBps, 6), "move": move,
                     "lastMove": dict(last)})
    return {"name": name, "description": description, "barCount": len(bars), "bars": bars}


def tick_above(p: Decimal, sign: int) -> tuple[str, str]:
    """Nearest 0.01 ticks just inside and just outside the 5 bps threshold from price p, in direction `sign`."""
    edge = p * (Decimal(sign) * Decimal(5) / Decimal(10_000)).exp()
    q = Decimal("0.01")
    if sign > 0:
        outside = edge.quantize(q, rounding="ROUND_CEILING")
        inside = outside - q
    else:
        outside = edge.quantize(q, rounding="ROUND_FLOOR")
        inside = outside + q
    return str(inside), str(outside)


def main(out_path: str) -> None:
    vectors = []
    vectors.append(build("no_move", "flat and sub-threshold moves: the record stays empty",
                         ["3000.00", "3000.00", "3001.00", "3000.00", "2999.00", "3000.40"]))
    vectors.append(build("first_bar", "a single bar has no return: empty record", ["3000.00"]))
    for p in ("1000.00", "3000.00", "9999.99"):
        up_in, up_out = tick_above(Decimal(p), 1)
        dn_in, dn_out = tick_above(Decimal(p), -1)
        vectors.append(build(f"threshold_up_{p}", f"from {p}: {up_in} is the last tick at or below +5 bps (no move); "
                             f"{up_out} is the first tick above (move +1, size 6)", [p, up_in, p, up_out]))
        vectors.append(build(f"threshold_down_{p}", f"from {p}: {dn_in} is the last tick at or above -5 bps (no move); "
                             f"{dn_out} is the first tick below (move -1, size 6)", [p, dn_in, p, dn_out]))
    vectors.append(build("ceil_sizes", "sizes round up: 9.995 bps -> 10, 10.018 -> 11, 49.875 -> 50, 50.221 -> 51",
                         ["3000.00", "3003.00", "3006.01", "3021.04", "3036.25"]))
    vectors.append(build("latest_wins", "a later -6.02 bps move (size 7) overwrites an earlier +29.99 bps move (size 30); sub-threshold bars keep the record",
                         ["3000.00", "3009.01", "3009.01", "3007.20", "3007.00"]))
    vectors.append(build("direction_flips", "up, down, up: direction follows the latest move",
                         ["3000.00", "3002.00", "2999.00", "3002.00"]))
    vectors.append(build("crash", "-2% then -1% seconds (-202.03 bps -> 203, -100.50 bps -> 101)", ["3000.00", "2940.00", "2910.60"]))
    vectors.append(build("gap_move", "3 missing seconds: the return across the gap (+6.66 bps) is a move at the bar after "
                         "the gap (gap rule (a))", ["3000.00", "3000.50", "3002.50"], [0, 1, 5]))
    vectors.append(build("gap_no_move", "a 10 s gap with a sub-threshold return across it: no move, record kept",
                         ["3000.00", "3003.00", "3004.00"], [0, 1, 12]))
    vectors.append(build("clamp", "a > 655% one-second return clamps sizeBps to 65535 with the true direction (spec section 5)",
                         ["1.00", "1000.00", "1.00"]))

    out = {
        "spec": "design/lastmove_spec.md",
        "generator": "test/reference/gen_lastmove_vectors.py",
        "moveBps": 5,
        "t0": T0,
        "count": len(vectors),
        "vectors": vectors,
    }
    with open(out_path, "w", encoding="utf-8", newline="\n") as f:
        json.dump(out, f, indent=2)
        f.write("\n")
    moves = sum(b["move"] for v in vectors for b in v["bars"])
    print(f"{len(vectors)} vectors, {sum(v['barCount'] for v in vectors)} bars, {moves} moves; float64 == exact on all")


if __name__ == "__main__":
    main(sys.argv[1])
