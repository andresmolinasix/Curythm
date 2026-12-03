"""Push-rule cost on the fixture days: pushes/day per policy, gas per push (Anvil, oracle model), cost/day on Base.

    python -m keepers.oracle_updater.cost --raw-dir <binance>/1s/raw --days 2026-11-21 2026-09-22 \\
        --base-rpc https://mainnet.base.org --out <file>.json

Gas comes from the test-only model of the proposal (``test/keepers/OracleTypedDataModel.sol``): it is an estimate
until A1/A3 measure the real oracle. Base prices are a snapshot taken when the tool runs (``eth_feeHistory`` over the
last 1,024 blocks; L1 data fee from the ``GasPriceOracle`` predeploy for a real signed push transaction).
"""

from __future__ import annotations

import argparse
import json
import statistics
from datetime import datetime, timezone

from .anvil import DEV_KEY, anvil, deploy_model
from .policy import PushPolicy
from .replay import run
from .source import BinanceFileSource
from .submitter import OracleSubmitter
from .typed_data import SignerSet

POLICIES = {
    "signal+dev10+hb300": dict(heartbeat_s=300),  # owner decision 2026-12-03: the default
    "signal+dev10+hb600": dict(heartbeat_s=600),
    "signal+hb300": dict(heartbeat_s=300, deviation_bps=None),
    "signal+hb600": dict(heartbeat_s=600, deviation_bps=None),
    "signal+dev10+fresh12+hb300": dict(heartbeat_s=300, keep_fresh_s=12),
    "every_second": dict(heartbeat_s=1, deviation_bps=None),  # ARCHITECTURE §6 as first written, for comparison
}
HORIZONS_S = (1, 10, 60, 300, 900, 3600)
GAS_PRICE_ORACLE = "0x420000000000000000000000000000000000000F"
KEYS = ["0x" + f"{i:064x}" for i in (1001, 2002, 3003)]


def _day_bounds(day: str) -> tuple[int, str]:
    start = int(datetime.strptime(day, "%Y-%m-%d").replace(tzinfo=timezone.utc).timestamp()) + 1
    prev = datetime.fromtimestamp(start - 2, timezone.utc).strftime("%Y-%m-%d")
    return start, prev


def _bars(raw_dir: str, day: str):
    start, prev = _day_bounds(day)
    return BinanceFileSource.raw_days(raw_dir, [prev, day], start - 3600, start + 86_400), start


def push_counts(raw_dir: str, day: str) -> dict:
    out = {}
    for name, kw in POLICIES.items():
        p = PushPolicy(**kw)
        bars, start = _bars(raw_dir, day)
        st = run(bars, p, start_ts=start)
        out[name] = {
            "pushes": st.pushes,
            "by_reason": dict(p.counts),
            "max_abs_change_bps_between_pushes": round(p.max_abs_change_bps, 2),
            "moves": st.moves,
        }
    return out


def max_move_over_horizon(raw_dir: str, day: str) -> dict:
    """Largest |pref(t) / pref(t − h) − 1| in bps over the day, per horizon h: how far the price can legitimately
    move while the oracle is not updated (input for maxChangeBps crash recovery, design note §3)."""
    from .reference import ReferenceState

    bars, start = _bars(raw_dir, day)
    st, ts, px = ReferenceState(), [], []
    for b in bars:
        o = st.update(b.ts, b.eth_close, b.usdc_close)
        ts.append(o.ts)
        px.append(o.pref)
    import numpy as np

    ts, px = np.array(ts), np.array(px)
    out = {}
    for h in HORIZONS_S:
        i = np.searchsorted(ts, ts - h)  # first bar at or after t − h (grid is complete)
        ok = (ts >= start) & (ts[i] == ts - h)
        out[f"{h}s"] = round(float(np.max(np.abs(px[ok] / px[i[ok]] - 1)) * 1e4), 1)
    return out


def gas_per_push(raw_dir: str, day: str, quorum: int) -> dict:
    bars, start = _bars(raw_dir, day)
    signers = SignerSet(KEYS)
    with anvil(timestamp=start - 3600) as w3:
        oracle = deploy_model(w3, signers.addresses, quorum)
        sub = OracleSubmitter(w3, oracle.address, signers, DEV_KEY, quorum=quorum, warp=True)
        st = run(bars, PushPolicy(heartbeat_s=300), submitter=sub, start_ts=start, keep_raw_txs=3)
    steady = st.gas[1:]  # the first push writes zero → non-zero slots
    return {
        "quorum": quorum,
        "pushes": len(st.gas),
        "gas_first": st.gas[0],
        "gas_median": int(statistics.median(steady)),
        "gas_max": max(steady),
        "calldata_bytes": st.calldata_bytes[1],
        "raw_tx_bytes": len(st.raw_txs[1]),
        "raw_tx_hex": "0x" + st.raw_txs[1].hex(),
    }


def base_prices(rpc: str, raw_tx_hex: str) -> dict:
    from web3 import Web3

    w3 = Web3(Web3.HTTPProvider(rpc, request_kwargs={"timeout": 30}))
    fh = w3.eth.fee_history(1024, "latest", [50, 90])
    base = sorted(fh["baseFeePerGas"])
    p50 = sorted(r[0] for r in fh["reward"])
    p90 = sorted(r[1] for r in fh["reward"])
    gpo = w3.eth.contract(
        address=GAS_PRICE_ORACLE,
        abi=[{"name": "getL1Fee", "type": "function", "stateMutability": "view",
              "inputs": [{"name": "_data", "type": "bytes"}], "outputs": [{"name": "", "type": "uint256"}]}],
    )
    med = lambda xs: xs[len(xs) // 2]  # noqa: E731
    return {
        "block": fh["oldestBlock"] + len(fh["reward"]) - 1,
        "blocks": len(fh["reward"]),
        "base_fee_wei_median": med(base),
        "base_fee_wei_max": base[-1],
        "priority_p50_wei_median": med(p50),
        "priority_p90_wei_median": med(p90),
        "l1_fee_wei_per_push": gpo.functions.getL1Fee(bytes.fromhex(raw_tx_hex[2:])).call(),
        "taken_at_utc": datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M"),
    }


def cost_table(counts: dict, gas: int, prices: dict, eth_usd: float) -> dict:
    out = {}
    for prio_name, prio in (("p50", prices["priority_p50_wei_median"]), ("p90", prices["priority_p90_wei_median"])):
        per_push_wei = gas * (prices["base_fee_wei_median"] + prio) + prices["l1_fee_wei_per_push"]
        for name, c in counts.items():
            usd = c["pushes"] * per_push_wei / 1e18 * eth_usd
            out.setdefault(name, {})[f"usd_per_day_priority_{prio_name}"] = round(usd, 2)
        out.setdefault("_per_push", {})[f"usd_priority_{prio_name}"] = round(per_push_wei / 1e18 * eth_usd, 6)
    return out


# Base snapshot taken by the full run on 2026-12-03 17:21 UTC (block 65,640,449, 1,024 blocks) and the quorum-2 gas
# median measured then on the test-only model. Used by `day` (no Anvil, no network); provisional until A1/A3.
SNAPSHOT = {
    "base_fee_wei_median": 5_002_290,
    "priority_p50_wei_median": 1_200_000,
    "priority_p90_wei_median": 15_625_001,
    "l1_fee_wei_per_push": 47_114_074_186,
    "taken_at_utc": "2026-12-03 17:21",
}
SNAPSHOT_GAS_Q2 = 60_409
SNAPSHOT_ETH_USD = 1662.01
A1_BOUND_BPS, A1_BOUND_BPS_PER_S = 150.0, 5.0  # A1 owner decision: maxChangeBps grows 5 bps/s since last accepted


def day_report(raw_dir: str, day: str, heartbeat_s: int = 300, deviation_bps: float = 10.0) -> dict:
    """One streamed day (only that day and a 1 h warm-up are read): pushes by reason, largest gap between consecutive
    pushes, largest 1 s / 10 s moves of pref, cost/day from the snapshot, and A1's time-scaled bound applied to the
    push sequence (rejections and how long the oracle would stay on a rejected streak)."""
    from collections import deque

    import psutil

    bars, start = _bars(raw_dir, day)
    p = PushPolicy(heartbeat_s=heartbeat_s, deviation_bps=deviation_bps)
    win: deque = deque(maxlen=11)  # pref of the last 11 seconds → 1 s and 10 s moves
    mx = {"1s": 0.0, "10s": 0.0}
    acc_ts = acc_px = None
    rejected, episodes, open_ep = 0, [], None
    max_bound_use = 0.0

    def on_obs(o):
        win.append((o.ts, o.pref))
        if len(win) >= 2 and win[-1][0] - win[-2][0] == 1:
            mx["1s"] = max(mx["1s"], abs(win[-1][1] / win[-2][1] - 1) * 1e4)
        if len(win) == 11 and win[-1][0] - win[0][0] == 10:
            mx["10s"] = max(mx["10s"], abs(win[-1][1] / win[0][1] - 1) * 1e4)

    def check_bound(o):
        nonlocal acc_ts, acc_px, rejected, open_ep, max_bound_use
        if acc_px is None:
            acc_ts, acc_px = o.ts, o.price
            return
        change = abs(o.price - acc_px) * 1e4 / acc_px
        bound = A1_BOUND_BPS + A1_BOUND_BPS_PER_S * (o.ts - acc_ts)
        max_bound_use = max(max_bound_use, change / bound)
        if change > bound:
            rejected += 1
            if open_ep is None:
                open_ep = {"from_ts": o.ts, "rejected": 0, "change_bps": round(change, 1)}
            open_ep["rejected"] += 1
        else:
            if open_ep is not None:
                open_ep["until_ts"] = o.ts
                open_ep["seconds"] = o.ts - open_ep["from_ts"]
                episodes.append(open_ep)
                open_ep = None
            acc_ts, acc_px = o.ts, o.price

    # Drive the policy here (same order as replay.run) so the bound sees exactly the pushed sequence.
    from .reference import ReferenceState

    ref = ReferenceState()
    n_bars = moves = 0
    pushes_seen = [0]
    for b in bars:
        o = ref.update(b.ts, b.eth_close, b.usdc_close)
        if o.ts < start:
            continue
        n_bars += 1
        moves += o.is_move
        on_obs(o)
        reason = p.reason(o)
        if reason is None:
            continue
        p.record(o, reason)
        pushes_seen[0] += 1
        check_bound(o)
    if open_ep is not None:
        open_ep["until_ts"] = None
        episodes.append(open_ep)

    pushes = pushes_seen[0]
    per_push = {
        k: (SNAPSHOT_GAS_Q2 * (SNAPSHOT["base_fee_wei_median"] + SNAPSHOT[f"priority_{k}_wei_median"])
            + SNAPSHOT["l1_fee_wei_per_push"]) / 1e18 * SNAPSHOT_ETH_USD
        for k in ("p50", "p90")
    }
    return {
        "day": day,
        "bars": n_bars,
        "moves_gt_5bps": moves,
        "policy": {"heartbeat_s": heartbeat_s, "deviation_bps": deviation_bps},
        "pushes": pushes,
        "by_reason": dict(p.counts),
        "max_gap_between_pushes_bps": round(p.max_abs_change_bps, 2),
        "max_move_1s_bps": round(mx["1s"], 2),
        "max_move_10s_bps": round(mx["10s"], 2),
        "cost_usd_per_day": {k: round(pushes * v, 2) for k, v in per_push.items()},
        "cost_basis": f"{SNAPSHOT_GAS_Q2} gas/push (quorum 2, model, provisional), Base snapshot {SNAPSHOT['taken_at_utc']}, ETH ${SNAPSHOT_ETH_USD}",
        "a1_bound": {
            "rule_bps": f"{A1_BOUND_BPS:g} + {A1_BOUND_BPS_PER_S:g}/s since last accepted",
            "rejected_updates": rejected,
            "episodes": episodes,
            "max_change_over_bound": round(max_bound_use, 3),
        },
        "peak_working_set_mb": round(psutil.Process().memory_info().peak_wset / 2**20, 1),
    }


def main(argv=None):
    import sys

    argv = sys.argv[1:] if argv is None else argv
    if argv[:1] == ["day"]:
        ap = argparse.ArgumentParser(prog="python -m keepers.oracle_updater.cost day")
        ap.add_argument("--raw-dir", required=True)
        ap.add_argument("--day", required=True)
        ap.add_argument("--out", required=True)
        a = ap.parse_args(argv[1:])
        rep = day_report(a.raw_dir, a.day)
        with open(a.out, "w", encoding="utf-8") as f:
            json.dump(rep, f, indent=1)
        print(json.dumps(rep, indent=1))
        return
    full(argv)


def full(argv=None):
    ap = argparse.ArgumentParser(prog="python -m keepers.oracle_updater.cost")
    ap.add_argument("--raw-dir", required=True)
    ap.add_argument("--days", nargs="+", required=True)
    ap.add_argument("--base-rpc", default="https://mainnet.base.org")
    ap.add_argument("--quorums", nargs="+", type=int, default=[1, 2, 3])
    ap.add_argument("--out", required=True)
    a = ap.parse_args(argv)

    rep = {"days": {}, "gas": {}}
    for d in a.days:
        rep["days"][d] = push_counts(a.raw_dir, d)
        rep.setdefault("max_move_bps", {})[d] = max_move_over_horizon(a.raw_dir, d)
    for q in a.quorums:
        rep["gas"][q] = gas_per_push(a.raw_dir, a.days[0], q)
    q_ref = 2 if 2 in a.quorums else a.quorums[0]
    rep["base"] = base_prices(a.base_rpc, rep["gas"][q_ref]["raw_tx_hex"])
    # ETH/USD: the reference price at the end of the last fixture-window day
    from .reference import ReferenceState

    last, st = None, ReferenceState()
    for b in _bars(a.raw_dir, "2026-12-01")[0]:
        last = st.update(b.ts, b.eth_close, b.usdc_close)
    rep["eth_usd"] = round(last.pref, 2)
    for q in a.quorums:
        rep.setdefault("cost", {})[q] = {
            d: cost_table(rep["days"][d], rep["gas"][q]["gas_median"], rep["base"], rep["eth_usd"]) for d in a.days
        }
    for g in rep["gas"].values():
        g.pop("raw_tx_hex")
    with open(a.out, "w", encoding="utf-8") as f:
        json.dump(rep, f, indent=1)
    print(json.dumps(rep, indent=1))


if __name__ == "__main__":
    main()
