"""Oracle updates from Binance 1 s bars, by G1's code: ``ReferenceState`` (pref, lastMove, the 65,535 clamp) and
``PushPolicy`` (signal, deviation, heartbeat). Nothing of the rule is reimplemented here; this module only feeds
bars, collects the pushes as ``OracleUpdate`` records, counts per-day figures, and snapshots/restores the state for the
next day's process.

Restoring uses the public API only: a fresh ``ReferenceState`` is fed the last ``WINDOW`` bars (which fully determine
its median window and previous close), then ``last_move``, ``gaps`` and ``clamped`` are set to the saved values.
"""

from __future__ import annotations

import dataclasses
import logging
from collections import deque
from typing import Iterable, Iterator

from keepers.oracle_updater import reference as g1_reference
from keepers.oracle_updater.policy import REASONS, PushPolicy
from keepers.oracle_updater.reference import MOVE_BPS, WINDOW, LastMove, ReferenceState
from keepers.oracle_updater.source import Bar

from .events import OracleUpdate


def policy_settings(deviation_bps: float | None = 10.0, heartbeat_s: int = 300, keep_fresh_s: int = 0) -> dict:
    """The push settings recorded in the manifest (moveBps is G1's constant)."""
    return {"deviation_bps": deviation_bps, "heartbeat_s": heartbeat_s, "keep_fresh_s": keep_fresh_s, "move_bps": MOVE_BPS}


class OracleFeed:
    """Feed aligned bars in time order; ``push(bar)`` returns the ``OracleUpdate`` if G1's policy pushes, else None."""

    def __init__(self, deviation_bps: float | None = 10.0, heartbeat_s: int = 300, keep_fresh_s: int = 0):
        self.ref = ReferenceState()
        self.policy = PushPolicy(heartbeat_s=heartbeat_s, keep_fresh_s=keep_fresh_s, deviation_bps=deviation_bps)
        self.bars: deque[Bar] = deque(maxlen=WINDOW)
        self.reset_day_counts()

    def reset_day_counts(self) -> None:
        self.day = {"bars": 0, "moves": 0, "clamped": 0, "reasons": {r: 0 for r in REASONS}}

    def warm(self, bar: Bar) -> None:
        """Update the reference without pushing (bars before the run's first day)."""
        self.ref.update(bar.ts, bar.eth_close, bar.usdc_close)
        self.bars.append(bar)

    def push(self, bar: Bar) -> OracleUpdate | None:
        o = self.ref.update(bar.ts, bar.eth_close, bar.usdc_close)
        self.bars.append(bar)
        self.day["bars"] += 1
        self.day["moves"] += o.is_move
        self.day["clamped"] += o.clamped_from is not None
        reason = self.policy.reason(o)
        if reason is None:
            return None
        self.policy.record(o, reason)
        self.day["reasons"][reason] += 1
        lm = o.last_move
        return OracleUpdate(o.ts, o.price, o.sqrt_price_x96, (lm.timestamp, lm.direction, lm.size_bps), reason)

    def run(self, bars: Iterable[Bar], start_ts: int | None = None) -> Iterator[OracleUpdate]:
        """Bars before ``start_ts`` only warm up; the rest may push."""
        for b in bars:
            if start_ts is not None and b.ts < start_ts:
                self.warm(b)
                continue
            u = self.push(b)
            if u is not None:
                yield u

    # --- checkpoint -------------------------------------------------------------------------------------------

    def snapshot(self) -> dict:
        lm = self.ref.last_move
        return {
            "bars": [[b.ts, b.eth_close, b.usdc_close] for b in self.bars],
            "last_move": [lm.timestamp, lm.direction, lm.size_bps],
            "ref_clamped": self.ref.clamped,
            "ref_gaps": self.ref.gaps,
            "policy": dataclasses.asdict(self.policy),
        }

    @classmethod
    def restore(cls, snap: dict) -> "OracleFeed":
        p = dict(snap["policy"])
        feed = cls(deviation_bps=p["deviation_bps"], heartbeat_s=p["heartbeat_s"], keep_fresh_s=p["keep_fresh_s"])
        feed.policy = PushPolicy(**p)
        g1_log = logging.getLogger(g1_reference.__name__)
        was = g1_log.disabled
        g1_log.disabled = True  # re-fed bars must not repeat clamp alerts already raised
        try:
            for ts, e, u in snap["bars"]:
                feed.warm(Bar(int(ts), e, u))
        finally:
            g1_log.disabled = was
        feed.ref.last_move = LastMove(*snap["last_move"])
        feed.ref.gaps = snap["ref_gaps"]
        feed.ref.clamped = snap["ref_clamped"]
        return feed
