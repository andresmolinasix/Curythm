"""Fixture-day selection and fixture slicing for G1 (and H1). Reads Binance files read-only; writes only to ``--out``.

Selection rule (recorded in ``test/fixtures/g1/README.md``):
  window   = the 90 most recent complete UTC days in the 90-day Binance files (2026-09-03 .. 2026-12-01);
  vol(day) = sqrt(sum of squared 1-minute log returns of pref) over the minute ends (``ts % 60 == 0``) whose second
             belongs to that day (``ts - 1``), pref per ``reference.reference_frame``;
  high     = argmax vol(day);
  median   = the lower median: the 45th of the 90 days sorted by vol ascending (index 44).
"""

from __future__ import annotations

import argparse
import io
import json
import os

from .reference import reference_frame
from .source import Bar, align, read_kline_closes, write_fixture

DAY = 86_400


def daily_vol(eth_file: str, usdc_file: str):
    import numpy as np
    import pandas as pd

    def load(p):
        d = pd.read_csv(p, usecols=["open_time_ms", "close"], dtype={"open_time_ms": "int64", "close": "float64"})
        return (d.open_time_ms.values // 1000 + 1).astype("int64"), d.close.values

    ts, eth = load(eth_file)
    ts2, usdc = load(usdc_file)
    if not (len(ts) == len(ts2) and (ts == ts2).all()):
        raise SystemExit("ETHUSDT and USDCUSDT grids differ")
    gaps = int((np.diff(ts) != 1).sum())
    ref = reference_frame(ts, eth, usdc)
    m = ref[ref.ts % 60 == 0]
    r = np.diff(np.log(m.pref.values))
    day = pd.to_datetime(m.ts.values[1:] - 1, unit="s", utc=True).strftime("%Y-%m-%d")
    vol = pd.Series(r * r).groupby(day).sum().pow(0.5)
    # Research check (c3_step2.daily / 02_markouts.md): sigma_r(day) = sqrt(mean r1m^2 * 525,600); monthly = median.
    sigma_r = pd.Series(r * r).groupby(day).mean().mul(365 * 1440).pow(0.5)
    moves = (ref.last_move_ts.values == ref.ts.values).astype(int)
    mday = pd.to_datetime(ref.ts.values - 1, unit="s", utc=True).strftime("%Y-%m-%d")
    n_moves = pd.Series(moves).groupby(mday).sum()
    return vol, n_moves, gaps, sigma_r


def select(vol) -> dict:
    s = vol.sort_values(kind="mergesort")
    if len(s) != 90:
        raise SystemExit(f"expected 90 days, got {len(s)}")
    return {"high": s.index[-1], "median": s.index[44]}


def slice_days(eth_files, usdc_files, day: str, warmup_s: int, out: str) -> int:
    import pandas as pd

    start = int(pd.Timestamp(day, tz="UTC").timestamp()) + 1  # first ts of the day (bar 00:00:00 closes at +1)
    lo, hi = start - warmup_s, start + DAY

    def stream(files):
        for p in files:
            yield from read_kline_closes(p, lo, hi)

    stats: dict = {}
    n = write_fixture((Bar(b.ts, b.eth_close, b.usdc_close) for b in align(stream(eth_files), stream(usdc_files), stats)), out)
    if stats["unmatched"]:
        raise SystemExit(f"{stats['unmatched']} unmatched seconds in {day}")
    return n


# Public test-only keys and domain for the committed Forge vectors (test/keepers/OracleTypedData.t.sol).
VECTOR_KEYS = ["0x" + f"{i:064x}" for i in (11, 22, 33)]
VECTOR_QUORUM = 2
VECTOR_CHAIN_ID = 31337
VECTOR_ORACLE = "0x00000000000000000000000000000000000C1A11"


def vectors(fixture: str, start_ts: int, n: int, heartbeat_s: int, out: str) -> int:
    """First ``n`` pushes of ``fixture`` (after ``start_ts``), signed 2-of-3 for the fixed test domain, as JSON."""
    from .policy import PushPolicy
    from .replay import run
    from .source import FixtureSource
    from .typed_data import SignerSet

    signers = SignerSet(VECTOR_KEYS)
    buf = io.StringIO()
    run(FixtureSource(fixture), PushPolicy(heartbeat_s), signers=signers, chain_id=VECTOR_CHAIN_ID,
        verifying_contract=VECTOR_ORACLE, quorum=VECTOR_QUORUM, jsonl=buf, start_ts=start_ts)
    recs = [json.loads(line) for line in buf.getvalue().splitlines()[:n]]
    doc = {
        "chainId": VECTOR_CHAIN_ID,
        "oracle": VECTOR_ORACLE,
        "quorum": VECTOR_QUORUM,
        "signers": signers.addresses,
        "count": len(recs),
        "updates": [
            {
                "price": r["price"],
                "sqrtPriceX96": r["sqrtPriceX96"],
                "timestamp": r["ts"],
                "moveTimestamp": r["lastMove"]["timestamp"],
                "moveDirection": r["lastMove"]["direction"],
                "moveSizeBps": r["lastMove"]["sizeBps"],
                "digest": r["digest"],
                "sig0": r["signatures"][0],
                "sig1": r["signatures"][1],
                "reason": r["reason"],
            }
            for r in recs
        ],
    }
    with open(out, "w", encoding="utf-8", newline="\n") as f:
        json.dump(doc, f, indent=1)
        f.write("\n")
    return len(recs)


def verify(bars, c1_parquet_dir: str, day: str) -> dict:
    """Stream ``bars`` through ``ReferenceState`` and compare every second of ``day`` with the research c1 output
    (``ref_1s/month=*/part.parquet``). Returns the comparison summary; raises AssertionError on a mismatch."""
    import glob

    import numpy as np
    import pandas as pd

    from .reference import ReferenceState

    start = int(pd.Timestamp(day, tz="UTC").timestamp()) + 1
    ref = pd.concat(pd.read_parquet(p) for p in sorted(glob.glob(os.path.join(c1_parquet_dir, "ref_1s", "*", "*.parquet"))))
    ref = ref[(ref.ts >= start) & (ref.ts < start + DAY)].reset_index(drop=True)
    st = ReferenceState()
    rows = []
    for b in bars:
        o = st.update(b.ts, b.eth_close, b.usdc_close)
        if start <= b.ts < start + DAY:
            rows.append((o.ts, o.eth, o.u, o.pref, o.price, o.last_move.timestamp or -1, o.last_move.direction))
    ours = pd.DataFrame(rows, columns=["ts", "eth", "u", "pref", "price", "last_move_ts", "last_move_sign"])
    assert len(ours) == len(ref) == DAY, (len(ours), len(ref))
    assert ref.last_move_ts.iloc[0] != -1, "warm-up holds no move: lastMove at day start would differ from full history"
    rel = lambda a, b: float(np.max(np.abs(a / b - 1)))  # noqa: E731
    out = {
        "day": day,
        "seconds": len(ours),
        "ts_equal": bool((ours.ts.values == ref.ts.values).all()),
        "eth_equal": bool((ours.eth.values == ref.eth.values).all()),
        "u_equal": bool((ours.u.values == ref.u.values).all()),
        "pref_max_rel_diff": rel(ours.pref.values, ref.pref.values),
        "price_wad_max_rel_diff": rel(ours.price.values.astype(float) / 1e18, ref.pref.values),
        "last_move_ts_equal": bool((ours.last_move_ts.values == ref.last_move_ts.values).all()),
        "last_move_sign_equal": bool((ours.last_move_sign.values == ref.last_move_sign.values).all()),
        "moves_in_day": int((ref.last_move_ts.values == ref.ts.values).sum()),
    }
    assert out["ts_equal"] and out["eth_equal"] and out["last_move_ts_equal"] and out["last_move_sign_equal"], out
    assert out["pref_max_rel_diff"] <= 1e-15 and out["price_wad_max_rel_diff"] <= 1e-12, out
    return out


def ci_hour(raw_dir: str, c1_out: str, day: str, out_dir: str) -> dict:
    """CI fixture: the hour of ``day`` with the most > 5 bps moves (research c1 output), with the previous hour as
    warm-up. Writes ``ci_hour_bars.csv.gz`` (aligned Binance closes, from the raw daily zips) and
    ``ci_hour_c1.csv`` (c1's ts, eth, u, pref, last_move_ts, last_move_sign for that hour; floats as repr)."""
    import glob

    import pandas as pd

    from .source import BinanceFileSource

    d0 = int(pd.Timestamp(day, tz="UTC").timestamp()) + 1
    ref = pd.concat(pd.read_parquet(p) for p in sorted(glob.glob(os.path.join(c1_out, "ref_1s", "*", "*.parquet"))))
    ref = ref[(ref.ts >= d0) & (ref.ts < d0 + DAY)]
    moves = (ref.last_move_ts == ref.ts).groupby((ref.ts - d0) // 3600).sum()
    hour = int(moves.sort_index().idxmax())  # first hour among ties
    h0 = d0 + hour * 3600
    prev = (pd.Timestamp(day) - pd.Timedelta(days=1)).strftime("%Y-%m-%d")
    src = BinanceFileSource.raw_days(raw_dir, [prev, day], h0 - 3600, h0 + 3600)
    n = write_fixture(src, os.path.join(out_dir, "ci_hour_bars.csv.gz"))
    exp = ref[(ref.ts >= h0) & (ref.ts < h0 + 3600)]
    assert exp.last_move_ts.iloc[0] != -1
    with open(os.path.join(out_dir, "ci_hour_c1.csv"), "w", encoding="utf-8", newline="\n") as f:
        f.write("ts,eth,u,pref,last_move_ts,last_move_sign\n")
        for r in exp.itertuples(index=False):
            f.write(f"{r.ts},{r.eth!r},{r.u!r},{r.pref!r},{r.last_move_ts},{r.last_move_sign}\n")
    return {"day": day, "hour_utc": hour, "start_ts": h0, "moves": int(moves[hour]), "bars": n, "expected": len(exp)}


def main(argv=None):
    ap = argparse.ArgumentParser(prog="python -m keepers.oracle_updater.fixtures")
    sub = ap.add_subparsers(dest="cmd", required=True)
    a = sub.add_parser("select", help="rank the 90 days by volatility and pick the fixture days")
    a.add_argument("--eth", required=True)
    a.add_argument("--usdc", required=True)
    a.add_argument("--out", required=True, help="JSON with the ranking and the chosen days")
    b = sub.add_parser("slice", help="aligned fixture for one day plus warm-up")
    b.add_argument("--eth", nargs="+", required=True)
    b.add_argument("--usdc", nargs="+", required=True)
    b.add_argument("--day", required=True)
    b.add_argument("--warmup", type=int, default=3600)
    b.add_argument("--out", required=True)
    v = sub.add_parser("vectors", help="signed Forge vectors from a fixture")
    v.add_argument("--fixture", required=True)
    v.add_argument("--start-ts", type=int, required=True)
    v.add_argument("--n", type=int, default=24)
    v.add_argument("--heartbeat", type=int, default=300)
    v.add_argument("--out", required=True)
    c = sub.add_parser("verify", help="compare the streaming updater with research c1 output for one day")
    c.add_argument("--raw-dir", required=True, help="Binance raw/ folder (daily zips), read-only")
    c.add_argument("--c1-out", required=True, help="c1 OUTD for that day (contains ref_1s/)")
    c.add_argument("--day", required=True)
    c.add_argument("--warmup", type=int, default=3600)
    h = sub.add_parser("ci-hour", help="one-hour CI fixture (bars + expected c1 rows)")
    h.add_argument("--raw-dir", required=True)
    h.add_argument("--c1-out", required=True)
    h.add_argument("--day", required=True)
    h.add_argument("--out-dir", required=True)
    args = ap.parse_args(argv)

    if args.cmd == "select":
        vol, n_moves, gaps, sigma_r = daily_vol(args.eth, args.usdc)
        monthly = sigma_r.groupby(sigma_r.index.str[:7]).median()
        pick = select(vol)
        rank = [
            {
                "day": d,
                "vol_1m_pct": round(float(v) * 100, 4),
                "sigma_r_ann_pct": round(float(sigma_r[d]) * 100, 2),
                "moves_gt_5bps": int(n_moves.get(d, 0)),
            }
            for d, v in vol.sort_values(ascending=False).items()
        ]
        os.makedirs(os.path.dirname(os.path.abspath(args.out)), exist_ok=True)
        with open(args.out, "w", encoding="utf-8") as f:
            json.dump({"rule": __doc__.split("Selection rule")[1].strip(), "grid_gaps": gaps, **pick,
                       "sigma_r_monthly_median_pct": {m: round(float(v) * 100, 2) for m, v in monthly.items()},
                       "ranking": rank}, f, indent=1)
        print(json.dumps(pick), "gaps", gaps)
    elif args.cmd == "verify":
        import pandas as pd

        from .source import BinanceFileSource

        start = int(pd.Timestamp(args.day, tz="UTC").timestamp()) + 1
        prev = (pd.Timestamp(args.day) - pd.Timedelta(days=1)).strftime("%Y-%m-%d")
        src = BinanceFileSource.raw_days(args.raw_dir, [prev, args.day], start - args.warmup, start + DAY)
        print(json.dumps(verify(src, args.c1_out, args.day), indent=1))
        if src.stats["unmatched"]:
            raise SystemExit(f"unmatched seconds: {src.stats['unmatched']}")
    elif args.cmd == "ci-hour":
        print(json.dumps(ci_hour(args.raw_dir, args.c1_out, args.day, args.out_dir)))
    elif args.cmd == "vectors":
        print(vectors(args.fixture, args.start_ts, args.n, args.heartbeat, args.out), "vectors")
    else:
        print(slice_days(args.eth, args.usdc, args.day, args.warmup, args.out), "rows")


if __name__ == "__main__":
    main()
