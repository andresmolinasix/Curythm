"""CLI: ``python -m keepers.oracle_updater replay ...`` (run from the repo root).

Keys come from the environment, never from arguments: ``ORACLE_SIGNER_KEYS`` (comma-separated hex private keys of the
N updaters) and, when submitting, ``ORACLE_RELAYER_KEY``.

Examples::

    # signed payloads for H1, no chain
    python -m keepers.oracle_updater replay --fixture test/fixtures/g1/ci_hour_bars.csv.gz --jsonl out.jsonl
    # one day from Binance raw zips, pushed to an oracle on Anvil (timestamps warped to the data)
    python -m keepers.oracle_updater replay --raw-dir <binance>/1s/raw --day 2026-11-21 \\
        --rpc http://127.0.0.1:8545 --oracle 0x... --warp
"""

from __future__ import annotations

import argparse
import json
import os
import sys
from datetime import datetime, timezone

from .policy import PushPolicy
from .replay import run
from .source import BinanceFileSource, FixtureSource
from .typed_data import SignerSet


def _day_start(day: str) -> int:
    return int(datetime.strptime(day, "%Y-%m-%d").replace(tzinfo=timezone.utc).timestamp()) + 1


def _prev_day(day: str) -> str:
    return datetime.fromtimestamp(_day_start(day) - 2, timezone.utc).strftime("%Y-%m-%d")


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="python -m keepers.oracle_updater")
    sub = ap.add_subparsers(dest="cmd", required=True)
    r = sub.add_parser("replay", help="replay Binance 1 s data through the updater")
    src = r.add_mutually_exclusive_group(required=True)
    src.add_argument("--fixture", help="aligned fixture file (ts,eth_close,usdc_close)")
    src.add_argument("--raw-dir", help="Binance raw/ folder with <SYM>-1s-<day>.zip (read-only)")
    r.add_argument("--day", help="with --raw-dir: UTC day to replay; the previous day warms up the reference")
    r.add_argument("--start-ts", type=int, help="first ts that may push (earlier bars only warm up)")
    r.add_argument("--heartbeat", type=int, default=300, help="seconds between heartbeat pushes (300–600)")
    r.add_argument("--keep-fresh", type=int, default=0, help="push every second while lastMove is younger than this")
    r.add_argument("--deviation-bps", type=float, default=10.0, help="price-only push above this |Δ| (0 = off)")
    r.add_argument("--max-change-bps", type=float, help="count pushes whose |Δprice| exceeds this bound")
    r.add_argument("--quorum", type=int, help="signatures per update (default: all keys)")
    r.add_argument("--chain-id", type=int, default=31337, help="EIP-712 domain for offline signing")
    r.add_argument("--verifying-contract", default="0x" + "00" * 20, help="EIP-712 domain for offline signing")
    r.add_argument("--jsonl", help="write one signed payload per push")
    r.add_argument("--rpc", help="submit to this JSON-RPC endpoint (needs --oracle and ORACLE_RELAYER_KEY)")
    r.add_argument("--oracle")
    r.add_argument("--warp", action="store_true", help="Anvil only: set each block's timestamp to the update's")
    r.add_argument("--priority-fee-wei", type=int)
    args = ap.parse_args(argv)

    keys = [k for k in os.environ.get("ORACLE_SIGNER_KEYS", "").split(",") if k]
    signers = SignerSet(keys) if keys else None
    if (args.jsonl or args.rpc) and signers is None:
        ap.error("set ORACLE_SIGNER_KEYS to sign updates")

    start_ts = args.start_ts
    if args.fixture:
        bars = FixtureSource(args.fixture)
    else:
        if not args.day:
            ap.error("--raw-dir needs --day")
        start_ts = start_ts or _day_start(args.day)
        bars = BinanceFileSource.raw_days(args.raw_dir, [_prev_day(args.day), args.day], start_ts - 3600, start_ts + 86_400)

    submitter = None
    verifying = args.verifying_contract
    chain_id = args.chain_id
    if args.rpc:
        from web3 import Web3

        from .submitter import OracleSubmitter

        relayer = os.environ.get("ORACLE_RELAYER_KEY")
        if not (args.oracle and relayer):
            ap.error("--rpc needs --oracle and ORACLE_RELAYER_KEY")
        w3 = Web3(Web3.HTTPProvider(args.rpc))
        submitter = OracleSubmitter(
            w3, args.oracle, signers, relayer, args.quorum, args.priority_fee_wei, check_digest=True, warp=args.warp
        )
        verifying, chain_id = submitter.oracle.address, submitter.chain_id

    policy = PushPolicy(args.heartbeat, args.keep_fresh, args.deviation_bps or None, args.max_change_bps)
    out = open(args.jsonl, "w", encoding="utf-8", newline="\n") if args.jsonl else None
    try:
        st = run(
            bars,
            policy,
            signers=signers,
            chain_id=chain_id,
            verifying_contract=verifying,
            quorum=args.quorum,
            jsonl=out,
            submitter=submitter,
            start_ts=start_ts,
        )
    finally:
        if out:
            out.close()
    summary = {
        "bars": st.bars,
        "moves": st.moves,
        "pushes": st.pushes,
        "by_reason": policy.counts,
        "max_abs_change_bps": round(policy.max_abs_change_bps, 2),
        "over_bound": policy.over_bound,
        "gaps": st.gaps,
        "size_clamped_alerts": st.clamped,
    }
    if st.gas:
        summary |= {"gas_min": min(st.gas), "gas_max": max(st.gas), "gas_mean": round(sum(st.gas) / len(st.gas))}
    json.dump(summary, sys.stdout, indent=1)
    print()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
