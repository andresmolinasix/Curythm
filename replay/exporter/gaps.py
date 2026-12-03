"""Gap counting on the 1 s Binance grid (lastMove spec §6, owner decision 2026-12-03).

A gap is a run of missing seconds between two received bars. The return across a gap still counts as a move (rule
(a), applied by G1's ``ReferenceState``); this module only counts. Buckets follow A2: 1 s, 2–5 s, 6–60 s and > 60 s
(a feed outage, listed individually).
"""

from __future__ import annotations

from dataclasses import dataclass, field

BUCKETS = ("1", "2-5", "6-60", ">60")
OUTAGE_S = 60


def bucket(missing: int) -> str:
    if missing <= 0:
        raise ValueError("a gap has at least one missing second")
    if missing == 1:
        return "1"
    if missing <= 5:
        return "2-5"
    if missing <= OUTAGE_S:
        return "6-60"
    return ">60"


@dataclass
class GapCounter:
    prev_ts: int | None = None
    runs: int = 0
    missing_seconds: int = 0
    by_length: dict = field(default_factory=lambda: {b: 0 for b in BUCKETS})
    outages: list = field(default_factory=list)  # [first missing second, length] for gaps > 60 s

    def feed(self, ts: int) -> int:
        """Register a received bar; returns the number of seconds missing just before it."""
        missing = 0
        if self.prev_ts is not None:
            if ts <= self.prev_ts:
                raise ValueError(f"non-increasing bar time {ts} after {self.prev_ts}")
            missing = ts - self.prev_ts - 1
            if missing:
                self.runs += 1
                self.missing_seconds += missing
                b = bucket(missing)
                self.by_length[b] += 1
                if b == ">60":
                    self.outages.append([self.prev_ts + 1, missing])
        self.prev_ts = ts
        return missing

    def to_json(self) -> dict:
        return {
            "by_length": dict(self.by_length),
            "missing_seconds": self.missing_seconds,
            "outages": [list(o) for o in self.outages],
            "runs": self.runs,
        }

    def reset_counts(self) -> None:
        """Start a new day's counts, keeping ``prev_ts`` so a gap across midnight is counted once (in the new day)."""
        self.runs = self.missing_seconds = 0
        self.by_length = {b: 0 for b in BUCKETS}
        self.outages = []
