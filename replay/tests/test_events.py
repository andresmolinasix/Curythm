"""Placement and order of oracle updates and swaps: both block times, the switch day, latency 0/1/2 s and the tie
rule."""

import pytest
from hypothesis import given
from hypothesis import strategies as st

from replay.exporter.blocks import BlockTimeError, Timeline, fit
from replay.exporter.events import (
    SWAP_KIND,
    UPDATE_KIND,
    OracleUpdate,
    merge,
    place,
    resolve_tie,
    sort_key,
)
from replay.tests.synth import make_swap, ts_2s, ts_fifth

B2 = 53_480_600  # a 2 s block (ts even? see ts_2s)
B5 = 60_167_800  # a 0.2 s block


def upd(ts, reason="signal"):
    return OracleUpdate(ts, 3_000 * 10**18 + ts, 4_339_505_179_874_779_489_431_521 + ts, (ts, 1, 6), reason)


def tl_2s():
    return Timeline(fit([(b, ts_2s(b)) for b in range(B2 - 200, B2 + 200, 7)]))


def tl_fifth():
    return Timeline(fit([(b, ts_fifth(b)) for b in range(B5 - 300, B5 + 300, 3)]))


def kinds(evs):
    return [(e["kind"], e["block"]) for e in evs]


def test_resolve_tie():
    assert resolve_tie("auto", 0) == "update-first"
    assert resolve_tie("auto", 1) == "swaps-first"
    assert resolve_tie("auto", 2) == "swaps-first"
    assert resolve_tie("update-first", 2) == "update-first"
    assert resolve_tie("swaps-first", 0) == "swaps-first"
    with pytest.raises(ValueError):
        resolve_tie("random", 1)
    with pytest.raises(ValueError):
        resolve_tie("auto", -1)


@pytest.mark.parametrize("latency", [0, 1, 2])
def test_2s_blocks_odd_and_even_seconds(latency):
    tl = tl_2s()
    t = ts_2s(B2)  # the block B2 has timestamp t; B2 + 1 has t + 2
    swaps = [make_swap(B2, 5, t), make_swap(B2 + 1, 3, t + 2)]
    # Observation at t - latency is effective at t: lands in B2. Observation one second later is effective at
    # t + 1, a second without a block: lands in B2 + 1.
    u0, u1 = upd(t - latency), upd(t - latency + 1)
    evs = merge(place([u0, u1], tl, latency), swaps, tl, resolve_tie("auto", latency))
    blocks = {e["fields"]["timestamp"]: e["block"] for e in evs if e["kind"] == UPDATE_KIND}
    assert blocks == {t - latency: B2, t - latency + 1: B2 + 1}
    for e in evs:
        if e["kind"] == UPDATE_KIND:
            assert e["ts"] == tl.ts(e["block"]) >= e["fields"]["timestamp"] + latency
    if latency == 0:  # update-first within a block
        assert kinds(evs) == [(UPDATE_KIND, B2), (SWAP_KIND, B2), (UPDATE_KIND, B2 + 1), (SWAP_KIND, B2 + 1)]
    else:  # swaps-first within a block
        assert kinds(evs) == [(SWAP_KIND, B2), (UPDATE_KIND, B2), (SWAP_KIND, B2 + 1), (UPDATE_KIND, B2 + 1)]


@pytest.mark.parametrize("latency", [0, 1, 2])
def test_fifth_second_blocks_within_second(latency):
    tl = tl_fifth()
    t = ts_fifth(B5)
    first = tl.first_block_at_or_after(t)
    # Swaps in the first and the fourth block of second t.
    swaps = [make_swap(first, 2, t), make_swap(first + 3, 1, t)]
    evs = merge(place([upd(t - latency)], tl, latency), swaps, tl, resolve_tie("auto", latency))
    (u,) = [e for e in evs if e["kind"] == UPDATE_KIND]
    assert u["block"] == first and u["ts"] == t
    if latency == 0:
        assert kinds(evs) == [(UPDATE_KIND, first), (SWAP_KIND, first), (SWAP_KIND, first + 3)]
    else:  # only the swap in the same (first) block ties; the later block of the second still comes after
        assert kinds(evs) == [(SWAP_KIND, first), (UPDATE_KIND, first), (SWAP_KIND, first + 3)]


@pytest.mark.parametrize("latency", [0, 1, 2])
def test_switch_day_order(latency):
    pre = [(b, ts_2s(b)) for b in range(53_550_000, 53_555_458, 61)] + [(53_555_457, ts_2s(53_555_457))]
    post = [(b, ts_fifth(b)) for b in range(53_556_990, 53_560_000, 13)]
    tl = Timeline(fit(pre + post))
    swaps = [make_swap(b, 1, t, i) for i, (b, t) in enumerate(pre + post)]
    t_sw = tl.ts(53_556_128)
    obs = sorted({ts_2s(53_555_000), ts_2s(53_555_457) + 1, t_sw - 1, t_sw, t_sw + 1, ts_fifth(53_557_500)})
    obs = [o - latency for o in obs]
    evs = merge(place([upd(o) for o in obs], tl, latency), swaps, tl, resolve_tie("auto", latency))
    assert len(evs) == len(swaps) + len(obs)
    assert [e["ts"] for e in evs] == sorted(e["ts"] for e in evs)
    assert [e["block"] for e in evs] == sorted(e["block"] for e in evs)
    for e in evs:
        if e["kind"] == UPDATE_KIND:
            b = e["block"]
            assert tl.ts(b) >= e["fields"]["timestamp"] + latency > tl.ts(b - 1)


@pytest.mark.parametrize("fifth", [False, True])
@pytest.mark.parametrize("latency", [0, 1, 2])
@pytest.mark.parametrize("mode", ["auto", "swaps-first", "update-first"])
def test_each_tie_mode_under_both_block_times(fifth, latency, mode):
    tl = tl_fifth() if fifth else tl_2s()
    b = B5 if fifth else B2
    t = tl.ts(b)
    first = tl.first_block_at_or_after(t)
    swaps = [make_swap(first, 4, t), make_swap(first + 1, 2, tl.ts(first + 1))]
    rule = resolve_tie(mode, latency)
    evs = merge(place([upd(t - latency)], tl, latency), swaps, tl, rule)
    same_block_first = UPDATE_KIND if rule == "update-first" else SWAP_KIND
    assert evs[0]["kind"] == same_block_first and evs[0]["block"] == evs[1]["block"] == first
    assert evs[2]["kind"] == SWAP_KIND and evs[2]["block"] == first + 1  # the next block is never a tie


def test_place_rejects_what_the_oracle_rejects():
    tl = tl_2s()
    t = ts_2s(B2)
    assert place([upd(t - 60)], tl, 60)[0]["ts"] == t  # age exactly 60 s is accepted
    with pytest.raises(ValueError, match="maxUpdateAge"):
        place([upd(t - 61)], tl, 61)


def test_place_rejects_future_drift_from_a_bad_timeline():
    class Back:  # a timeline that would place an update in a block 2 s before its timestamp
        def first_block_at_or_after(self, ts):
            return 1

        def ts(self, block):
            return 98

    with pytest.raises(ValueError, match="maxFutureDrift"):
        place([upd(100)], Back(), 0)


def test_updates_must_increase():
    with pytest.raises(ValueError, match="not increasing"):
        place([upd(100), upd(100)], tl_2s(), 1)


def test_swap_off_segment_fails_loudly():
    tl = tl_2s()
    with pytest.raises(BlockTimeError):
        merge([], [make_swap(B2, 1, ts_2s(B2) + 1)], tl, "swaps-first")


def test_merge_needs_resolved_tie():
    with pytest.raises(ValueError):
        merge([], [], tl_2s(), "auto")


def test_duplicate_swap_key_fails():
    tl = tl_2s()
    s = make_swap(B2, 1, ts_2s(B2))
    with pytest.raises(ValueError, match="duplicate"):
        merge([], [s, s], tl, "swaps-first")


@given(
    latency=st.sampled_from([0, 1, 2]),
    tie=st.sampled_from(["auto", "swaps-first", "update-first"]),
    fifth=st.booleans(),
    obs=st.sets(st.integers(min_value=0, max_value=400), max_size=40),
    sw=st.lists(st.tuples(st.integers(min_value=0, max_value=600), st.integers(min_value=0, max_value=3)), max_size=60),
)
def test_fuzz_merge_invariants(latency, tie, fifth, obs, sw):
    tl = tl_fifth() if fifth else tl_2s()
    b0 = B5 - 300 if fifth else B2 - 200
    swaps = sorted({(b0 + db, li) for db, li in sw})
    swaps = [make_swap(b, li, tl.ts(b), i) for i, (b, li) in enumerate(swaps)]
    t0 = tl.ts(b0)
    updates = [upd(t0 + o) for o in sorted(obs)]
    rule = resolve_tie(tie, latency)
    evs = merge(place(updates, tl, latency), swaps, tl, rule)
    # Nothing lost or duplicated.
    assert len(evs) == len(swaps) + len(updates)
    assert sorted(e["fields"]["logIndex"] for e in evs if e["kind"] == SWAP_KIND) == sorted(s.log_index for s in swaps)
    # Strictly ordered by the key; time never goes back; updates placed at the first block at/after E.
    keys = [sort_key(e, rule) for e in evs]
    assert keys == sorted(keys) and len(set(keys)) == len(keys)
    assert all(a["ts"] <= b["ts"] for a, b in zip(evs, evs[1:]))
    for e in evs:
        if e["kind"] == UPDATE_KIND:
            eff = e["fields"]["timestamp"] + latency
            assert tl.ts(e["block"]) >= eff > tl.ts(e["block"] - 1)
