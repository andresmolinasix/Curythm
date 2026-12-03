"""Replay events: oracle updates and swaps, their placement in blocks, their order and their JSON encoding.

Event (one JSON object per line, keys sorted)::

    {"block": int, "fields": {...}, "kind": "oracleUpdate" | "swap", "ts": int}

``ts`` is the timestamp of ``block`` (what a replay warps to). Integers are JSON integers at full precision.

Placement of an oracle update (owner brief, H1):

* effective time ``E = timestamp + latency_s`` (keeper latency; default 1 s, also 0 s and 2 s);
* ``block`` = the first block whose timestamp ≥ ``E`` (``blocks.Timeline``). With 2 s blocks an update effective at
  a second without a block lands in the next block; with 0.2 s blocks it lands in the first of the five blocks of
  that second, so swaps in the later blocks of that second come after it;
* ``fields.timestamp`` stays the signed observation second (Binance bar-close second), always ≤ the block's
  timestamp. ``place`` asserts what the real oracle (A1) checks, so a replay never contains an update it would
  reject: ``block ts − timestamp ≤ MAX_UPDATE_AGE_S`` (60 s) and ``timestamp ≤ block ts + MAX_FUTURE_DRIFT_S``.

Order: by block, then the tie rule between an update and the swaps of the same block, then ``logIndex`` for swaps and
the update timestamp for updates. Tie rules: ``swaps-first`` (the swaps of that block execute before the update),
``update-first``, and ``auto`` (the default): ``update-first`` when ``latency_s == 0``, else ``swaps-first``.
"""

from __future__ import annotations

from dataclasses import dataclass
from typing import Iterable

from .blocks import Timeline
from .swaps import Swap

TIE_RULES = ("auto", "swaps-first", "update-first")
MAX_UPDATE_AGE_S = 60  # A1 maxUpdateAge default: the oracle rejects an update older than this at execution
MAX_FUTURE_DRIFT_S = 1  # A1 maxFutureDrift default: the oracle rejects an update this far ahead of block.timestamp
UPDATE_KIND, SWAP_KIND = "oracleUpdate", "swap"


@dataclass(frozen=True)
class OracleUpdate:
    """One push decided by G1's PushPolicy, before placement. ``last_move`` = (timestamp, direction, sizeBps)."""

    timestamp: int
    price: int
    sqrt_price_x96: int
    last_move: tuple[int, int, int]
    reason: str


def resolve_tie(tie_rule: str, latency_s: int) -> str:
    if tie_rule not in TIE_RULES:
        raise ValueError(f"tie rule must be one of {TIE_RULES}")
    if latency_s < 0:
        raise ValueError("latency_s must be >= 0")
    if tie_rule == "auto":
        return "update-first" if latency_s == 0 else "swaps-first"
    return tie_rule


def effective_time(u: OracleUpdate, latency_s: int) -> int:
    return u.timestamp + latency_s


def update_event(u: OracleUpdate, block: int, block_ts: int) -> dict:
    lm_ts, lm_dir, lm_size = u.last_move
    return {
        "block": block,
        "fields": {
            "lastMove": {"direction": lm_dir, "sizeBps": lm_size, "timestamp": lm_ts},
            "price": u.price,
            "reason": u.reason,
            "sqrtPriceX96": u.sqrt_price_x96,
            "timestamp": u.timestamp,
        },
        "kind": UPDATE_KIND,
        "ts": block_ts,
    }


def swap_event(s: Swap) -> dict:
    return {
        "block": s.block,
        "fields": {
            "amount0": s.amount0,
            "amount1": s.amount1,
            "fee": s.fee,
            "liquidity": s.liquidity,
            "logIndex": s.log_index,
            "sender": s.sender,
            "sqrtPriceX96": s.sqrt_price_x96,
            "tick": s.tick,
            "txHash": s.tx_hash,
        },
        "kind": SWAP_KIND,
        "ts": s.ts,
    }


def sort_key(ev: dict, tie: str) -> tuple[int, int, int]:
    """(block, rank, within): rank 0 goes first in a block; ``within`` is logIndex or the update timestamp."""
    upd = ev["kind"] == UPDATE_KIND
    rank = (0 if upd else 1) if tie == "update-first" else (1 if upd else 0)
    within = ev["fields"]["timestamp"] if upd else ev["fields"]["logIndex"]
    return ev["block"], rank, within


def place(updates: Iterable[OracleUpdate], timeline: Timeline, latency_s: int) -> list[dict]:
    """Oracle-update events placed in blocks. Updates must be in strictly increasing timestamp order."""
    out, prev = [], None
    for u in updates:
        if prev is not None and u.timestamp <= prev:
            raise ValueError(f"update timestamps not increasing: {u.timestamp} after {prev}")
        prev = u.timestamp
        b = timeline.first_block_at_or_after(effective_time(u, latency_s))
        bts = timeline.ts(b)
        if bts - u.timestamp > MAX_UPDATE_AGE_S:
            raise ValueError(f"update {u.timestamp} placed at block ts {bts}: older than maxUpdateAge")
        if u.timestamp > bts + MAX_FUTURE_DRIFT_S:
            raise ValueError(f"update {u.timestamp} placed at block ts {bts}: beyond maxFutureDrift")
        out.append(update_event(u, b, bts))
    return out


def merge(update_events: Iterable[dict], swaps: Iterable[Swap], timeline: Timeline, tie: str) -> list[dict]:
    """All events in replay order. Every swap is checked against the block-time segments (raises on a mismatch)."""
    if tie not in ("swaps-first", "update-first"):
        raise ValueError("resolve the tie rule first (resolve_tie)")
    evs = list(update_events)
    for s in swaps:
        timeline.check(s.block, s.ts)
        evs.append(swap_event(s))
    evs.sort(key=lambda e: sort_key(e, tie))
    for a, b in zip(evs, evs[1:]):
        if sort_key(a, tie) == sort_key(b, tie):
            raise ValueError(f"duplicate event key {sort_key(a, tie)}")
        if b["ts"] < a["ts"]:
            raise ValueError(f"event time decreases at block {b['block']}")
    return evs
