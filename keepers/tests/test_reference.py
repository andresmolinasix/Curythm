"""Reference rule, on-chain encoding and the streaming == vectorised property."""

import math
from fractions import Fraction

import numpy as np
import pytest
from hypothesis import given, settings
from hypothesis import strategies as st

from keepers.oracle_updater.reference import (
    MAX_SIZE_BPS,
    MOVE_THRESHOLD,
    WINDOW,
    LastMove,
    ReferenceState,
    parse_close,
    price_from_sqrt,
    price_wad,
    reference_frame,
    size_bps,
    sqrt_price_x96,
)
from keepers.oracle_updater.typed_data import PriceUpdate


def fmt8(x_e8: int) -> str:
    return f"{x_e8 // 10**8}.{x_e8 % 10**8:08d}"


# ------------------------------------------------------------------ parsing and encoding


def test_parse_close_exact():
    assert parse_close("3707.61000000") == 370761000000
    assert parse_close("0.99930000") == 99930000
    with pytest.raises(ValueError):
        parse_close("1.000000001")


def test_price_wad_known_value():
    # 3707.61 / 0.9993 × 1e18, half-up
    assert price_wad(parse_close("3707.61"), parse_close("0.9993"), 1) == round(Fraction(370761, 100) / Fraction(9993, 10000) * 10**18)
    # even window: U = (0.9992 + 0.9993) / 2
    p = price_wad(parse_close("3707.61"), parse_close("0.9992") + parse_close("0.9993"), 2)
    assert p == round(Fraction(370761, 100) / Fraction(19985, 20000) * 10**18)


@given(st.integers(1, 10**12), st.integers(1, 10**9), st.sampled_from([1, 2]))
def test_price_wad_is_rounded_exact_quotient(eth, u, den):
    q = Fraction(eth * den * 10**18, u)
    assert abs(price_wad(eth, u, den) - q) <= Fraction(1, 2)


@given(st.integers(10**15, 10**25))  # $0.001 .. $10M per ETH
def test_sqrt_price_round_trip_within_tolerance(price):
    s = sqrt_price_x96(price)
    back = price_from_sqrt(s)
    assert back <= price
    assert (price - back) * 10_000 <= price  # 1 bp oracle tolerance (in fact ≪ 1e-9 relative)
    assert s < 2**160


def test_sqrt_price_known_value():
    # 3000 USDC/ETH → raw 3000e6/1e18 = 3e-9 → sqrt × 2^96
    s = sqrt_price_x96(3000 * 10**18)
    assert abs(s / 2**96 - math.sqrt(3e-9)) / math.sqrt(3e-9) < 1e-12
    with pytest.raises(ValueError):
        sqrt_price_x96(0)


# ------------------------------------------------------------------ streaming rule


def test_warmup_median_and_window():
    r = ReferenceState()
    o1 = r.update(100, "2000", "1.0002")
    assert o1.u == 1.0002 and o1.last_move == LastMove()
    o2 = r.update(101, "2000", "1.0000")
    assert o2.u == pytest.approx(1.0001, abs=1e-15)
    for i in range(WINDOW):
        o = r.update(102 + i, "2000", "0.9990")
    assert o.u == 0.9990  # the two early values have left the window


def test_move_strict_threshold_direction_and_size():
    r = ReferenceState()
    r.update(1, "1000.00", "1")
    o = r.update(2, "1000.50", "1")  # ln(1.0005) = 4.9988 bps < 5: no move
    assert not o.is_move and o.last_move.timestamp == 0
    o = r.update(3, "1001.10", "1")  # +5.997 bps
    assert o.is_move and o.last_move == LastMove(3, 1, 6)
    o = r.update(4, "1001.10", "1")
    assert not o.is_move and o.last_move == LastMove(3, 1, 6)  # carried
    o = r.update(5, "990.00", "1")  # −111.5 bps
    assert o.last_move == LastMove(5, -1, 112)  # ceil


def test_threshold_is_strict_at_equality():
    a, b = 1000.0, 1000.6
    r = ReferenceState(move_threshold=abs(math.log(b / a)))
    r.update(1, "1000.0", "1")
    assert not r.update(2, "1000.6", "1").is_move


def test_rejects_time_going_back_and_counts_gaps():
    r = ReferenceState()
    r.update(10, "1", "1")
    r.update(13, "1", "1")
    assert r.gaps == 2
    with pytest.raises(ValueError):
        r.update(13, "1", "1")


@st.composite
def series(draw):
    n = draw(st.integers(2, 400))
    steps = draw(st.lists(st.integers(-300, 300), min_size=n, max_size=n))  # cents
    eth = np.cumsum(np.array(steps)) + 300_000  # around $3000.00
    eth = np.clip(eth, 1000, None)
    u = draw(st.lists(st.integers(99_950, 100_050), min_size=n, max_size=n))  # 0.99950 .. 1.00050, many ties
    return [int(e) * 10**6 for e in eth], [int(x) * 10**3 for x in u]


@settings(max_examples=200, deadline=None)
@given(series())
def test_streaming_equals_vectorised(s):
    eth_e8, u_e8 = s
    ts = list(range(1_000, 1_000 + len(eth_e8)))
    r = ReferenceState()
    obs = [r.update(t, fmt8(e), fmt8(u)) for t, e, u in zip(ts, eth_e8, u_e8)]
    df = reference_frame(ts, [e / 1e8 for e in eth_e8], [u / 1e8 for u in u_e8])
    np.testing.assert_array_equal(df.u.values, [o.u for o in obs])
    np.testing.assert_allclose(df.pref.values, [o.pref for o in obs], rtol=0, atol=0)
    np.testing.assert_array_equal(df.last_move_ts.values, [o.last_move.timestamp or -1 for o in obs])
    np.testing.assert_array_equal(df.last_move_sign.values, [o.last_move.direction for o in obs])
    np.testing.assert_array_equal(df.last_move_size_bps.values, [o.last_move.size_bps for o in obs])
    for o in obs:  # the exact integer price agrees with the float reference
        assert abs(o.price / 1e18 - o.pref) <= 1e-12 * o.pref


@given(st.integers(-2_000, 2_000).filter(lambda x: x != 0))
def test_size_bps_ceil_matches_strict_threshold(step):
    """ceil(|r| bps) > 5 ⇔ |r| > 5 bps, so an on-chain `sizeBps > moveBps` agrees with the off-chain move rule."""
    r = ReferenceState(move_threshold=0.0)  # record every nonzero return to inspect sizeBps
    r.update(1, "1000.00", "1")
    o = r.update(2, fmt8(100_000_000_000 + step * 10**5), "1")
    size = abs(math.log(o.eth / 1000.0)) * 1e4
    assert o.last_move.size_bps == math.ceil(size)
    assert (o.last_move.size_bps > 5) == (size > 5)


# ------------------------------------------------------------------ sizeBps clamp (lastmove_spec §5)


def test_size_bps_clamp_boundaries():
    assert MAX_SIZE_BPS == 65_535
    assert size_bps(6.5534) == (65_534, None)
    assert size_bps(6.55349) == (65_535, None)  # ceil → exactly the max: not clamped
    assert size_bps(6.55351) == (65_535, 65_536)  # ceil → 65,536: clamped
    assert size_bps(13.8155) == (65_535, 138_155)  # huge move


@pytest.mark.parametrize("before,after,direction", [("1.00000000", "1000000.00000000", 1), ("1000000.00000000", "1.00000000", -1)])
def test_huge_move_is_clamped_with_true_direction_and_alert(before, after, direction, caplog):
    r = ReferenceState()
    r.update(1, before, "1")
    with caplog.at_level("WARNING"):
        o = r.update(2, after, "1")
    assert o.is_move and o.last_move == LastMove(2, direction, 65_535)
    assert o.clamped_from == math.ceil(abs(math.log(o.eth / float(before))) * 1e4) > 65_535
    assert r.clamped == 1 and "clamped" in caplog.text
    # the clamped record still encodes on chain (the updater never refuses to push)
    PriceUpdate.from_observation(o)
    df = reference_frame([1, 2], [float(before), float(after)], [1.0, 1.0])
    assert df.last_move_size_bps.tolist() == [0, 65_535]


def test_typed_data_still_rejects_out_of_range_size():
    """Backstop: a hand-built update above uint16 is still refused before signing."""
    with pytest.raises(ValueError):
        PriceUpdate(3000 * 10**18, 1, 10, LastMove(10, 1, 65_536))
    PriceUpdate(3000 * 10**18, 1, 10, LastMove(10, 1, 65_535))


def test_threshold_constant_matches_research():
    assert MOVE_THRESHOLD == 5.0 / 1e4
