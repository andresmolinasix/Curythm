"""When the updater pushes (owner decision 2026-12-03: no 1 s pushes).

A push is due at second ``ts`` when any of these holds:

* ``signal``: the backtested signal fires: ``ts`` is itself a > moveBps 1 s ETHUSDT move (a new ``lastMove``);
* ``deviation``: the price moved more than ``deviation_bps`` (default 10 bps) from the last pushed price. The push
  updates price and sqrtPriceX96 and carries lastMove unchanged (owner decision 2026-12-03);
* ``heartbeat``: ``ts - last_push_ts >= heartbeat_s`` (default 300 s; the owner's range is 5–10 min);
* ``fresh``: optional, ``keep_fresh_s > 0``: ``ts - lastMove.timestamp < keep_fresh_s``, i.e. keep pushing every
  second while a move is within the trigger window W, so the hook's ``maxOracleAge`` (2 s) does not turn the
  surcharge off for the rest of W. Off by default: the owner chose option (b) (the trigger uses lastMove whenever
  its age ≤ W, whatever the price's age; price and NAV staleness 360 s), see ``design/changes/G1-oracle-typed-data.md``.
* ``first``: nothing pushed yet.

Priority when several hold: first, signal, deviation, fresh, heartbeat.

The oracle also rejects |Δprice| > ``maxChangeBps`` against the latest stored price. ``max_change_bps`` here is the
updater-side mirror: an update over the bound is still pushed (the oracle decides); it is counted so the parameter
can be set from data.
"""

from __future__ import annotations

from dataclasses import dataclass, field

from .reference import Observation

REASONS = ("first", "signal", "deviation", "fresh", "heartbeat")


@dataclass
class PushPolicy:
    heartbeat_s: int = 300
    keep_fresh_s: int = 0
    deviation_bps: float | None = 10.0
    max_change_bps: float | None = None
    last_push_ts: int | None = None
    last_push_price: int | None = None
    counts: dict = field(default_factory=lambda: {r: 0 for r in REASONS})
    over_bound: int = 0
    max_abs_change_bps: float = 0.0

    def __post_init__(self):
        if self.heartbeat_s <= 0 or self.keep_fresh_s < 0:
            raise ValueError("heartbeat_s must be > 0 and keep_fresh_s >= 0")
        if self.deviation_bps is not None and self.deviation_bps <= 0:
            raise ValueError("deviation_bps must be > 0 (or None to disable)")

    def reason(self, o: Observation) -> str | None:
        """Why ``o`` should be pushed, or None. Priority: first, signal, deviation, fresh, heartbeat."""
        if self.last_push_ts is None:
            return "first"
        if o.is_move:
            return "signal"
        if self.deviation_bps is not None:
            if abs(o.price - self.last_push_price) * 10_000 > self.deviation_bps * self.last_push_price:
                return "deviation"
        lm = o.last_move.timestamp
        if self.keep_fresh_s and lm and o.ts - lm < self.keep_fresh_s:
            return "fresh"
        if o.ts - self.last_push_ts >= self.heartbeat_s:
            return "heartbeat"
        return None

    def record(self, o: Observation, reason: str) -> float:
        """Register a push of ``o``; returns |Δprice| in bps against the previous push (0 for the first)."""
        change = 0.0
        if self.last_push_price is not None:
            change = abs(o.price - self.last_push_price) * 1e4 / self.last_push_price
            self.max_abs_change_bps = max(self.max_abs_change_bps, change)
            if self.max_change_bps is not None and change > self.max_change_bps:
                self.over_bound += 1
        self.counts[reason] += 1
        self.last_push_ts, self.last_push_price = o.ts, o.price
        return change
