"""Generate test/fixtures/gap_swaps.json for B2 (GapTrigger) from the raw research inputs (read-only).

Re-implements, verbatim, the research definitions the fixture must match:
  - P_ref (research/curated/c1_reference.py, proposal 001): ETHUSDT 1 s close ÷ trailing 60 × 1 s rolling median of
    USDCUSDT closes (min_periods = 1); bar ts = open_time + 1 s; P_ref(t) = value at ts == t (complete 1 s grid).
  - swaps (research/curated/c2_swaps.py): ordered by (block, log_index); price_pre = previous swap's post price
    (s / 2^96)² · 1e12; q = amount_eth (ETH received by the trader); fee_rate = event fee F / 1e6; exclusions: zero
    amounts and post price > 5 % off ETHUSDT at the same second (they stay in the price chain).
  - d_signed = −sign(q) · (price_pre − P_ref) / P_ref; x = d_signed − fee_rate (research/curated/c8_step4.py).
The processed research outputs (data/processed/curated) are not needed; the raw files are read only.

Sample (seeded): per pool, NRAND random swaps of the month plus the NNEAR swaps closest to each threshold
δ ∈ {0, 400} pips (0 and 4 bps, the exploratory rows of Step 4 §3b), deduplicated.

Fixture columns (parallel arrays; big integers as decimal strings):
  pool, block, logIndex, zeroForOne (q < 0), sqrtPriceX96 (pre-swap, exact integer from the previous swap event),
  priceWad (round(P_ref · 1e18)), feePips (event fee F), xNanoPips (round(x · 1e15), i.e. x in 1e-9 pips, from the
  research's float formula; used only to find rows near the threshold), researchFlag_<δ> (the research's float flag
  x > δ, taken before any rounding).
Near-ties are real: arbitrage swaps often leave the pool exactly at P_ref · (1 ± fee), so the next swap has
|x| < 1e-9 pips. The research's own float x carries ~3e-10 pips of noise there.

Requires pandas + pyarrow. Usage:
  python -P test/reference/gen_gap_swaps.py --lab C:/Users/Asus/Desktop/tempLab [--month 2026-10] [--seed 11]
"""
import argparse
import json
import os
from decimal import Decimal

import numpy as np
import pandas as pd
import pyarrow.dataset as ds

POOLS = {"base_030": "swaps_eth_usdc_030_base_v4.parquet", "base_005": "swaps_eth_usdc_005_base_v4.parquet"}
BIN_FILES = {"ETHUSDT": "ETHUSDT_1s_2026-09-03_2026-12-01.csv.gz", "USDCUSDT": "USDCUSDT_1s_2026-09-03_2026-12-01.csv.gz"}
WIN = 60
DELTAS_PIPS = [0, 400]
NRAND = 60
NNEAR = 40


def load_ref(lab):
    out = {}
    for sym, f in BIN_FILES.items():
        d = pd.read_csv(os.path.join(lab, "binance_spot", "1s", f), usecols=["open_time_ms", "close"])
        d["ts"] = d.open_time_ms // 1000 + 1
        out[sym] = d.sort_values("ts")[["ts", "close"]].reset_index(drop=True)
    eth, usdc = out["ETHUSDT"], out["USDCUSDT"]
    assert (eth.ts.values == usdc.ts.values).all() and (np.diff(eth.ts.values) == 1).all(), "1 s grids must align"
    u = usdc.close.rolling(WIN, min_periods=1).median().values
    return pd.DataFrame({"ts": eth.ts.values, "eth": eth.close.values, "pref": eth.close.values / u})


def load_swaps(lab, file, t0, t1):
    dset = ds.dataset(os.path.join(lab, "uniswap_v4_swaps", "data", file))
    cols = ["block", "log_index", "timestamp", "amount_eth", "amount_usdc", "sqrt_price_x96", "fee"]
    # One day of lead-in so the first swap of the window has its pre-swap price.
    flt = (ds.field("timestamp") >= pd.Timestamp(t0 - 86_400, unit="s", tz="UTC")) & (
        ds.field("timestamp") < pd.Timestamp(t1, unit="s", tz="UTC"))
    d = dset.to_table(columns=cols, filter=flt).to_pandas().sort_values(["block", "log_index"]).reset_index(drop=True)
    d["ts"] = (d.timestamp.astype("int64") // 10**9).astype("int64")
    return d


def build(lab, pool, file, ref, t0, t1, rng):
    sw = load_swaps(lab, file, t0, t1)
    s_int = [int(x) for x in sw.sqrt_price_x96.values]
    post = (sw.sqrt_price_x96.astype(float).values / 2**96) ** 2 * 1e12
    sw["price_pre"] = np.r_[np.nan, post[:-1]]
    sw["sqrt_pre"] = pd.Series([0] + s_int[:-1], index=sw.index, dtype=object)  # exact ints (no float cast)
    sw["price_post"] = post
    r0, r1 = int(ref.ts.iloc[0]), int(ref.ts.iloc[-1])
    sw = sw[(sw.ts >= max(t0, r0)) & (sw.ts < min(t1, r1 + 1))].copy()
    i = (sw.ts - r0).values
    sw["P_ref"] = ref.pref.values[i]
    eth_t = ref.eth.values[i]
    zero = (sw.amount_eth == 0) | (sw.amount_usdc == 0)
    off = np.abs(sw.price_post / eth_t - 1) > 0.05
    sw = sw[~zero & ~off & sw.price_pre.notna()].copy()
    sw["d_signed"] = -np.sign(sw.amount_eth) * (sw.price_pre - sw.P_ref) / sw.P_ref
    sw["x_pips"] = (sw.d_signed - sw.fee / 1e6) * 1e6

    pick = set(rng.choice(sw.index.values, size=min(NRAND, len(sw)), replace=False).tolist())
    for dl in DELTAS_PIPS:
        pick |= set((sw.x_pips - dl).abs().nsmallest(NNEAR).index.tolist())
    sel = sw.loc[sorted(pick)]
    print(f"{pool}: {len(sw):,} swaps in window, {len(sel)} sampled")
    return [
        dict(pool=pool, block=int(r.block), logIndex=int(r.log_index), zeroForOne=bool(r.amount_eth < 0),
             sqrtPriceX96=str(int(r.sqrt_pre)), priceWad=str(int((Decimal(repr(float(r.P_ref))) * 10**18).to_integral_value())),
             feePips=int(r.fee), xNanoPips=str(int(round(float(r.x_pips) * 1e9))),
             **{f"researchFlag_{dl}": bool(float(r.x_pips) > dl) for dl in DELTAS_PIPS})
        for r in sel.itertuples()
    ]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--lab", required=True)
    ap.add_argument("--month", default="2026-10")
    ap.add_argument("--seed", type=int, default=11)
    ap.add_argument("--out", default=os.path.join(os.path.dirname(__file__), "..", "fixtures", "gap_swaps.json"))
    a = ap.parse_args()
    t0 = int(pd.Timestamp(a.month + "-01", tz="UTC").timestamp())
    t1 = int((pd.Timestamp(a.month + "-01", tz="UTC") + pd.offsets.MonthBegin(1)).timestamp())
    rng = np.random.default_rng(a.seed)
    ref = load_ref(a.lab)
    rows = []
    for pool, file in POOLS.items():
        rows += build(a.lab, pool, file, ref, t0, t1, rng)
    keys = ["pool", "block", "logIndex", "zeroForOne", "sqrtPriceX96", "priceWad", "feePips", "xNanoPips"]
    keys += [f"researchFlag_{dl}" for dl in DELTAS_PIPS]
    fx = {"source": f"research Step 4 definitions on raw Base v4 swaps + Binance 1 s, month {a.month}, seed {a.seed}",
          "deltasPips": DELTAS_PIPS, "count": len(rows)}
    fx.update({k: [r[k] for r in rows] for k in keys})
    with open(a.out, "w", encoding="utf-8", newline="\n") as f:
        json.dump(fx, f, indent=1)
        f.write("\n")
    print(f"wrote {len(rows)} rows to {os.path.normpath(a.out)}")


if __name__ == "__main__":
    main()
