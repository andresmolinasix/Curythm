"""Replay driver: bars → reference → push policy → signed update → sink (JSONL and/or chain submitter).

The same loop runs live in I2 with a live ``BarSource``. JSONL records (one per push) are the hand-off to H1:
``{ts, reason, price, sqrtPriceX96, lastMove: {timestamp, direction, sizeBps}, digest, signatures, changeBps}``.
"""

from __future__ import annotations

import json
from dataclasses import dataclass, field
from typing import Iterable, TextIO

from .policy import PushPolicy
from .reference import Observation, ReferenceState
from .source import Bar
from .typed_data import PriceUpdate, SignerSet, digest


@dataclass
class ReplayStats:
    bars: int = 0
    pushes: int = 0
    moves: int = 0
    first_ts: int | None = None
    last_ts: int | None = None
    gas: list = field(default_factory=list)
    calldata_bytes: list = field(default_factory=list)
    raw_txs: list = field(default_factory=list)
    gaps: int = 0
    clamped: int = 0  # sizeBps clamp alerts (lastmove_spec §5)


def run(
    bars: Iterable[Bar],
    policy: PushPolicy,
    *,
    signers: SignerSet | None = None,
    chain_id: int = 31337,
    verifying_contract: str = "0x" + "00" * 20,
    quorum: int | None = None,
    jsonl: TextIO | None = None,
    submitter=None,
    start_ts: int | None = None,
    on_observation=None,
    keep_raw_txs: int = 0,
) -> ReplayStats:
    """Replay ``bars``. Bars before ``start_ts`` only warm up the reference (no pushes, not counted)."""
    ref = ReferenceState()
    st = ReplayStats()
    for b in bars:
        o: Observation = ref.update(b.ts, b.eth_close, b.usdc_close)
        if start_ts is not None and b.ts < start_ts:
            continue
        st.bars += 1
        st.moves += o.is_move
        st.first_ts = st.first_ts or b.ts
        st.last_ts = b.ts
        if on_observation:
            on_observation(o)
        reason = policy.reason(o)
        if reason is None:
            continue
        change = policy.record(o, reason)
        st.pushes += 1
        u = PriceUpdate.from_observation(o)
        rec = None
        if jsonl is not None or (submitter is None and signers is not None):
            d = digest(u, chain_id, verifying_contract)
            sigs = signers.sign(d, quorum) if signers else []
            rec = {
                "ts": o.ts,
                "reason": reason,
                "price": str(u.price),
                "sqrtPriceX96": str(u.sqrt_price_x96),
                "lastMove": {
                    "timestamp": u.last_move.timestamp,
                    "direction": u.last_move.direction,
                    "sizeBps": u.last_move.size_bps,
                },
                "digest": "0x" + d.hex(),
                "signatures": ["0x" + s.hex() for s in sigs],
                "changeBps": round(change, 4),
            }
        if submitter is not None:
            r = submitter.submit(u)
            if r.status != 1:
                raise RuntimeError(f"update reverted at ts {o.ts}: {r.tx_hash}")
            st.gas.append(r.gas_used)
            st.calldata_bytes.append(r.calldata_bytes)
            if len(st.raw_txs) < keep_raw_txs:
                st.raw_txs.append(r.raw_tx)
        if jsonl is not None:
            jsonl.write(json.dumps(rec, separators=(",", ":")) + "\n")
    st.gaps = ref.gaps
    st.clamped = ref.clamped
    return st
