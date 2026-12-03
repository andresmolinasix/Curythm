"""Block-time segments: 2 s and 0.2 s fits, placement, the switch day, ambiguity and inconsistency."""

import pytest
from hypothesis import given
from hypothesis import strategies as st

from replay.exporter.blocks import BlockTimeError, Segment, Timeline, fit
from replay.tests.synth import FIFTH_S_OFFSET, TWO_S_OFFSET, ts_2s, ts_fifth

SWITCH = 53_556_128  # derived on the real 2026-11-05 data


def test_fit_2s_and_place_odd_second():
    pairs = [(b, ts_2s(b)) for b in range(53_480_588, 53_480_588 + 400, 7)]
    (seg,) = fit(pairs)
    assert (seg.period_ms, seg.offset_ms) == (2000, TWO_S_OFFSET)
    tl = Timeline([seg])
    b = 53_480_600
    t = tl.ts(b)
    assert tl.first_block_at_or_after(t) == b
    assert tl.first_block_at_or_after(t + 1) == b + 1  # no block at t + 1: next block, at t + 2
    assert tl.ts(b + 1) == t + 2


def test_fit_fifth_second_and_place_within_second():
    pairs = [(b, ts_fifth(b)) for b in range(60_167_765, 60_167_765 + 300, 3)]
    (seg,) = fit(pairs)
    assert (seg.period_ms, seg.offset_ms) == (200, FIFTH_S_OFFSET)
    tl = Timeline([seg])
    t = ts_fifth(60_167_800)
    first = tl.first_block_at_or_after(t)
    assert [tl.ts(first + k) for k in range(5)] == [t] * 5
    assert tl.ts(first - 1) == t - 1 and tl.ts(first + 5) == t + 1


def test_switch_day_two_segments_derived_switch():
    pre = [(b, ts_2s(b)) for b in range(53_523_728, 53_555_458, 501)] + [(53_555_457, ts_2s(53_555_457))]
    post = [(b, ts_fifth(b)) for b in range(53_556_990, 53_600_000, 997)]
    segs = fit(pre + post)
    assert len(segs) == 2
    a, b = segs
    assert a.end_block == b.start_block == SWITCH
    assert b.switch_block_derived and not a.switch_block_derived
    assert (b.uncertain_from_block, b.uncertain_to_block) == (53_555_457, 53_556_990)
    tl = Timeline(segs)
    assert tl.ts(SWITCH - 1) <= tl.ts(SWITCH)  # time never goes back
    assert tl.ts(SWITCH) == 1_793_901_601  # 18:00:01 UTC
    for blk, t in pre + post:
        tl.check(blk, t)
    # Times before the switch map into the 2 s segment, after it into the 0.2 s one.
    t_before = tl.ts(53_555_000) + 1
    assert tl.segment_of(tl.first_block_at_or_after(t_before)) is a
    t_after = tl.ts(53_570_000)
    blk = tl.first_block_at_or_after(t_after)
    assert tl.segment_of(blk) is b and tl.ts(blk) == t_after and tl.ts(blk - 1) == t_after - 1
    assert tl.in_uncertain_window(SWITCH) and not tl.in_uncertain_window(53_570_000)


def test_ambiguous_phase_raises_and_prior_resolves():
    one = [(60_167_765, ts_fifth(60_167_765))]
    with pytest.raises(BlockTimeError, match="phase not determined"):
        fit(one)
    prior = fit([(b, ts_fifth(b)) for b in range(60_000_000, 60_000_400, 3)])[0]
    (seg,) = fit(one, prior=prior)
    assert (seg.period_ms, seg.offset_ms) == (prior.period_ms, prior.offset_ms)
    assert seg.start_block == prior.start_block and seg.last_seen_block == 60_167_765


def test_prior_then_switch_at_start_of_day():
    prior = fit([(b, ts_2s(b)) for b in range(53_500_000, 53_555_458, 997)] + [(53_555_457, ts_2s(53_555_457))])[0]
    post = [(b, ts_fifth(b)) for b in range(53_556_990, 53_560_000, 31)]
    segs = fit(post, prior=prior)
    assert len(segs) == 2 and segs[1].start_block == SWITCH and segs[1].switch_block_derived


def test_inconsistent_swap_fails_loudly():
    tl = Timeline(fit([(b, ts_2s(b)) for b in range(53_480_588, 53_480_988, 9)]))
    with pytest.raises(BlockTimeError, match="segments give"):
        tl.check(53_480_600, ts_2s(53_480_600) + 1)


def test_non_monotonic_pairs_fail_loudly():
    with pytest.raises(BlockTimeError, match="not monotonic"):
        fit([(10, 100), (9, 101)])
    with pytest.raises(BlockTimeError, match="not monotonic"):
        fit([(10, 100), (11, 99)])


def test_no_segments():
    assert fit([]) == []
    with pytest.raises(BlockTimeError):
        Timeline([])


@given(
    period=st.sampled_from([2000, 200]),
    offset=st.integers(min_value=0, max_value=10**6),
    start=st.integers(min_value=1, max_value=10**8),
    steps=st.lists(st.integers(min_value=0, max_value=40), min_size=12, max_size=60),
    probe=st.integers(min_value=0, max_value=4000),
)
def test_fuzz_fit_recovers_mapping_and_placement(period, offset, start, steps, probe):
    truth = Segment(period, offset, 0, None, 0, 0)
    blocks, b = [], start
    for s in steps:
        b += s
        blocks.append(b)
    # Cover every phase of a second so the fit is pinned (real days have hundreds of swaps).
    blocks += [b + k for k in range(1, 11)]
    pairs = [(x, truth.ts(x)) for x in blocks]
    tl = Timeline(fit(pairs))
    for x, t in pairs:
        assert tl.ts(x) == t
    t = truth.ts(start) + probe
    blk = tl.first_block_at_or_after(t)
    assert tl.ts(blk) >= t > tl.ts(blk - 1) or tl.ts(blk) == t and tl.ts(blk - 1) < t
    assert tl.ts(blk) - t < period / 1000 + 1
