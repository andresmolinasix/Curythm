"""Base block-time segments, fitted from the swaps' own ``(block, timestamp)`` pairs.

Base produces blocks at a fixed period: 2 s until 2026-11-05 (about 18:00 UTC), then 0.2 s (five blocks per whole
second, all with the same ``block.timestamp``). Within one segment

    ts(block) = floor((period_ms × block + offset_ms) / 1000)

Every observed pair constrains ``offset_ms`` to ``[1000·ts − period·block, 1000·ts − period·block + 999]``. The
mapping only depends on ``floor(offset_ms / g)`` with ``g = gcd(period_ms, 1000)``, so the fit intersects these
intervals and keeps the canonical ``offset_ms = g × floor(lo / g)``. If the surviving interval still spans two
values of ``floor(offset / g)`` (too few swaps to pin the phase), the segment is *ambiguous* and the fit raises unless
a previous segment that fits the pairs is supplied.

Between two segments no swap is observed. The switch block is derived as the last block whose timestamp under the
new segment is not earlier than the old segment's timestamp of the block before it (no time stall, time never goes
back). It is flagged ``switch_block_derived`` together with the uncertain window: only oracle updates placed inside
that window can get a different block number, and no swap lies in it, so the event order cannot change.
"""

from __future__ import annotations

from dataclasses import asdict, dataclass
from math import gcd
from typing import Iterable, Sequence

PERIODS_MS = (2000, 200)


class BlockTimeError(ValueError):
    """The swaps contradict the fitted block-time segments (a real inconsistency: fail loudly)."""


@dataclass(frozen=True)
class Segment:
    period_ms: int
    offset_ms: int
    start_block: int  # first block this segment applies to (derived switch block for later segments)
    end_block: int | None  # first block of the next segment, None = open-ended
    first_seen_block: int  # observed swap blocks that pinned the fit
    last_seen_block: int
    switch_block_derived: bool = False
    uncertain_from_block: int | None = None  # window in which the switch block is not observed (exclusive bounds)
    uncertain_to_block: int | None = None

    def ts(self, block: int) -> int:
        return (self.period_ms * block + self.offset_ms) // 1000

    def first_block_at_or_after(self, ts: int) -> int:
        """Smallest block ``b`` (no bound check) with ``ts(b) >= ts``."""
        # ts(b) >= t  ⇔  period·b + offset >= 1000·t  ⇔  b >= ceil((1000·t − offset) / period)
        return -((self.offset_ms - 1000 * ts) // self.period_ms)

    def contains(self, block: int) -> bool:
        return block >= self.start_block and (self.end_block is None or block < self.end_block)

    def to_json(self) -> dict:
        return asdict(self)


def _interval(period: int, block: int, ts: int) -> tuple[int, int]:
    lo = 1000 * ts - period * block
    return lo, lo + 999


def _canonical(period: int, lo: int, hi: int) -> int | None:
    """Canonical offset for the interval, or None if the interval admits two different mappings."""
    g = gcd(period, 1000)
    return g * (lo // g) if lo // g == hi // g else None


class _Fit:
    """Running intersection of the offset intervals, one per candidate period."""

    def __init__(self, first: tuple[int, int]):
        b, t = first
        self.first = self.last = b
        self.iv = {p: _interval(p, b, t) for p in PERIODS_MS}

    def add(self, block: int, ts: int) -> bool:
        new = {}
        for p, (lo, hi) in self.iv.items():
            a, z = _interval(p, block, ts)
            lo2, hi2 = max(lo, a), min(hi, z)
            if lo2 <= hi2:
                new[p] = (lo2, hi2)
        if not new:
            return False
        self.iv, self.last = new, block
        return True


def _consistent(seg: Segment, pairs: Sequence[tuple[int, int]]) -> bool:
    return all(seg.ts(b) == t for b, t in pairs)


def fit(pairs: Iterable[tuple[int, int]], prior: Segment | None = None) -> list[Segment]:
    """Fit segments to ``(block, ts)`` pairs sorted by block. ``prior`` (the previous day's last segment) is reused
    when it explains the leading pairs, which pins the phase of a day with few swaps. Raises ``BlockTimeError`` on
    unsorted input, a phase that cannot be pinned, or a switch that makes time go backwards."""
    pairs = list(pairs)
    if not pairs:
        return [prior] if prior is not None else []
    for (b0, t0), (b1, t1) in zip(pairs, pairs[1:]):
        if b1 < b0 or t1 < t0:
            raise BlockTimeError(f"pairs not monotonic: ({b1}, {t1}) after ({b0}, {t0})")

    runs: list[tuple[_Fit, list[tuple[int, int]]]] = []
    cur = _Fit(pairs[0])
    members = [pairs[0]]
    for b, t in pairs[1:]:
        if cur.add(b, t):
            members.append((b, t))
        else:
            runs.append((cur, members))
            cur, members = _Fit((b, t)), [(b, t)]
    runs.append((cur, members))

    segs: list[Segment] = []
    for i, (f, mem) in enumerate(runs):
        if i == 0 and prior is not None:
            if _consistent(prior, mem):
                # The previous segment continues: keep its phase, extend what was seen.
                segs.append(_replace(prior, end_block=None, last_seen_block=f.last))
                continue
            segs.append(_replace(prior, end_block=None))  # a switch at the start of these pairs
        cands = [(p, _canonical(p, lo, hi)) for p, (lo, hi) in f.iv.items()]
        cands = [(p, o) for p, o in cands if o is not None]
        if not (len(f.iv) == 1 and len(cands) == 1):
            raise BlockTimeError(
                f"block-time phase not determined by the swaps in blocks [{f.first}, {f.last}] "
                f"(candidate periods {sorted(f.iv)}); give a prior segment"
            )
        p, o = cands[0]
        segs.append(Segment(p, o, start_block=f.first, end_block=None, first_seen_block=f.first, last_seen_block=f.last))
    # Derive switch blocks between consecutive segments.
    out = [segs[0]]
    for nxt in segs[1:]:
        prev = out[-1]
        s = _switch_block(prev, nxt)
        out[-1] = _replace(prev, end_block=s)
        out.append(
            _replace(
                nxt,
                start_block=s,
                switch_block_derived=True,
                uncertain_from_block=prev.last_seen_block,
                uncertain_to_block=nxt.first_seen_block,
            )
        )
    return out


def _replace(seg: Segment, **kw) -> Segment:
    d = asdict(seg)
    d.update(kw)
    return Segment(**d)


def _switch_block(a: Segment, b: Segment) -> int:
    """Last block ``s`` in ``(a.last_seen, b.first_seen]`` with ``b.ts(s) >= a.ts(s - 1)``: the switch that keeps
    timestamps non-decreasing with the smallest time jump."""
    lo, hi = a.last_seen_block + 1, b.first_seen_block
    if b.ts(lo) < a.ts(lo - 1):
        raise BlockTimeError(f"no consistent switch between blocks {a.last_seen_block} and {b.first_seen_block}")
    # b.ts(s) - a.ts(s-1) is non-increasing in s when b's period is shorter; binary search the last s where it is >= 0.
    if b.period_ms > a.period_ms:
        return lo  # slower new segment: switch as early as possible keeps time monotonic
    while lo < hi:
        mid = (lo + hi + 1) // 2
        if b.ts(mid) >= a.ts(mid - 1):
            lo = mid
        else:
            hi = mid - 1
    return lo


class Timeline:
    """Block ↔ time mapping over a list of segments ordered by block."""

    def __init__(self, segments: Sequence[Segment]):
        if not segments:
            raise BlockTimeError("no segments")
        self.segments = list(segments)

    def segment_of(self, block: int) -> Segment:
        for s in self.segments:
            if s.contains(block) or (s is self.segments[0] and block < s.start_block):
                return s
        raise BlockTimeError(f"block {block} outside the fitted segments")

    def ts(self, block: int) -> int:
        return self.segment_of(block).ts(block)

    def check(self, block: int, ts: int) -> None:
        if self.ts(block) != ts:
            raise BlockTimeError(f"swap block {block} has timestamp {ts}, segments give {self.ts(block)}")

    def first_block_at_or_after(self, ts: int) -> int:
        for i, s in enumerate(self.segments):
            b = s.first_block_at_or_after(ts)
            if i:  # later segments start at their switch block; the first one extrapolates backwards
                b = max(b, s.start_block)
            if s.end_block is None or b < s.end_block:
                return b
        raise BlockTimeError(f"time {ts} beyond the last segment")  # pragma: no cover - last segment is open-ended

    def in_uncertain_window(self, block: int) -> bool:
        return any(
            s.switch_block_derived and s.uncertain_from_block < block < s.uncertain_to_block for s in self.segments
        )
