"""File sources, push policy, EIP-712 typed data and signer set."""

import gzip
import io
import zipfile

import pytest
from eth_account import Account
from eth_utils import keccak
from hypothesis import given
from hypothesis import strategies as st

from keepers.oracle_updater.policy import PushPolicy
from keepers.oracle_updater.reference import LastMove, Observation
from keepers.oracle_updater.source import (
    Bar,
    FixtureSource,
    align,
    open_time_to_ts,
    read_kline_closes,
    write_fixture,
)
from keepers.oracle_updater.typed_data import (
    LAST_MOVE_TYPEHASH,
    PRICE_UPDATE_TYPEHASH,
    PriceUpdate,
    SignerSet,
    digest,
)

KEYS = ["0x" + f"{i:064x}" for i in (11, 22, 33)]
ORACLE = "0x00000000000000000000000000000000000000A1"

# ------------------------------------------------------------------ sources


def test_open_time_units():
    assert open_time_to_ts(1733097600000) == 1733097601  # ms (2024)
    assert open_time_to_ts(1748822400000000) == 1748822401  # µs (2025+)


def test_reads_consolidated_and_raw(tmp_path):
    cons = tmp_path / "ETHUSDT_1s_x.csv.gz"
    with gzip.open(cons, "wt") as f:
        f.write("open_time_ms,open_time_utc,open,high,low,close,base_volume\n")
        f.write("1733097600000,2024-12-02 00:00:00,1,1,1,3707.61000000,1\n")
        f.write("1733097601000,2024-12-02 00:00:01,1,1,1,3707.40000000,1\n")
    assert list(read_kline_closes(str(cons))) == [(1733097601, "3707.61000000"), (1733097602, "3707.40000000")]
    raw = tmp_path / "ETHUSDT-1s-2025-06-02.zip"
    with zipfile.ZipFile(raw, "w") as z:
        z.writestr(
            "ETHUSDT-1s-2025-06-02.csv",
            "1748822400000000,2539.2,2539.21,2539.2,2539.21000000,0.09,1748822400999999,229.7,13,0.03,89.8,0\n"
            "1748822401000000,2539.2,2539.21,2539.2,2539.20000000,0.09,1748822401999999,229.7,13,0.03,89.8,0\n",
        )
    assert list(read_kline_closes(str(raw), start_ts=1748822402)) == [(1748822402, "2539.20000000")]
    assert list(read_kline_closes(str(raw), end_ts=1748822402)) == [(1748822401, "2539.21000000")]


def test_align_counts_unmatched():
    stats = {}
    bars = list(align([(1, "a"), (2, "b"), (4, "d")], [(2, "x"), (3, "y"), (4, "z"), (5, "w")], stats))
    assert bars == [Bar(2, "b", "x"), Bar(4, "d", "z")]
    assert stats["unmatched"] == 3


def test_fixture_round_trip_is_deterministic(tmp_path):
    bars = [Bar(10, "1.5", "0.9999"), Bar(11, "1.6", "1.0001")]
    a, b = tmp_path / "a.csv.gz", tmp_path / "b.csv.gz"
    assert write_fixture(bars, str(a)) == 2
    write_fixture(bars, str(b))
    assert a.read_bytes() == b.read_bytes()
    assert list(FixtureSource(str(a))) == bars
    assert list(FixtureSource(str(a), start_ts=11)) == bars[1:]


# ------------------------------------------------------------------ policy


def obs(ts, move_ts=0, is_move=False, price=3000 * 10**18):
    lm = LastMove(move_ts, 1 if move_ts else 0, 6 if move_ts else 0)
    return Observation(ts, 3000.0, 1.0, 3000.0, price, 1, lm, is_move)


def test_policy_reasons_and_priority():
    p = PushPolicy(heartbeat_s=300, keep_fresh_s=12)
    assert p.reason(obs(100)) == "first"
    p.record(obs(100), "first")
    assert p.reason(obs(101)) is None
    assert p.reason(obs(150, 150, True)) == "signal"
    p.record(obs(150, 150, True), "signal")
    assert p.reason(obs(161, 150)) == "fresh"
    assert p.reason(obs(162, 150)) is None
    assert p.reason(obs(450, 150)) == "heartbeat"
    assert p.counts == {"first": 1, "signal": 1, "deviation": 0, "fresh": 0, "heartbeat": 0}


def test_policy_without_keep_fresh_and_change_bound():
    p = PushPolicy(heartbeat_s=600, max_change_bps=50, deviation_bps=None)
    p.record(obs(0), "first")
    assert p.reason(obs(5, 1)) is None  # an old move does not push
    assert p.reason(obs(599)) is None and p.reason(obs(600)) == "heartbeat"
    assert p.record(obs(600, price=3018 * 10**18), "heartbeat") == pytest.approx(60.0)
    assert p.over_bound == 1 and p.max_abs_change_bps == pytest.approx(60.0)
    with pytest.raises(ValueError):
        PushPolicy(heartbeat_s=0)


def test_policy_deviation_push_and_priority():
    p = PushPolicy(heartbeat_s=300, keep_fresh_s=12, deviation_bps=10)
    p.record(obs(0), "first")
    base = 3000 * 10**18
    assert p.reason(obs(1, price=base + base * 10 // 10_000)) is None  # exactly 10 bps: not above the band
    assert p.reason(obs(2, price=base + base * 11 // 10_000)) == "deviation"
    assert p.reason(obs(3, price=base - base * 11 // 10_000)) == "deviation"
    # signal beats deviation; deviation beats fresh and heartbeat
    assert p.reason(obs(4, 4, True, price=base * 2)) == "signal"
    assert p.reason(obs(5, 4, price=base * 2)) == "deviation"
    assert p.reason(obs(400, price=base * 2)) == "deviation"
    p.record(obs(5, 4, price=base * 2), "deviation")
    assert p.reason(obs(6, 4, price=base * 2)) == "fresh"  # deviation measured from the new pushed price
    assert p.counts["deviation"] == 1
    with pytest.raises(ValueError):
        PushPolicy(deviation_bps=0)


@given(st.integers(-200, 200))
def test_policy_deviation_band_property(bps_x10):
    """A non-move second pushes for deviation iff |Δ| > 10 bps, before the heartbeat is due."""
    p = PushPolicy(heartbeat_s=300)
    base = 3000 * 10**18
    p.record(obs(0, price=base), "first")
    price = base + base * bps_x10 // 100_000
    want = abs(price - base) * 10_000 > 10 * base
    assert (p.reason(obs(10, price=price)) == "deviation") == want


# ------------------------------------------------------------------ typed data


def _u(**kw):
    d = dict(
        price=3000 * 10**18,
        sqrt_price_x96=4339505179874779489431521,
        timestamp=1_800_000_000,
        last_move=LastMove(1_799_999_990, -1, 7),
    )
    d.update(kw)
    return PriceUpdate(**d)


def test_typehashes():
    assert PRICE_UPDATE_TYPEHASH == keccak(
        text="PriceUpdate(uint128 price,uint160 sqrtPriceX96,uint40 timestamp,LastMove lastMove)"
        "LastMove(uint40 timestamp,int8 direction,uint16 sizeBps)"
    )


def _manual_digest(u: PriceUpdate, chain_id: int, verifying: str) -> bytes:
    """Independent EIP-712 encoding (words, two's complement) to cross-check eth_account."""

    def w(x: int) -> bytes:
        return (x % 2**256).to_bytes(32, "big")

    dom_th = keccak(text="EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)")
    dom = keccak(dom_th + keccak(text="CuratedPriceOracle") + keccak(text="1") + w(chain_id) + w(int(verifying, 16)))
    lm = u.last_move
    mh = keccak(LAST_MOVE_TYPEHASH + w(lm.timestamp) + w(lm.direction) + w(lm.size_bps))
    sh = keccak(PRICE_UPDATE_TYPEHASH + w(u.price) + w(u.sqrt_price_x96) + w(u.timestamp) + mh)
    return keccak(b"\x19\x01" + dom + sh)


@given(
    st.integers(1, 2**128 - 1),
    st.integers(1, 2**160 - 1),
    st.integers(1, 2**40 - 1),
    st.sampled_from([-1, 1]),
    st.integers(0, 2**16 - 1),
    st.integers(1, 2**64),
)
def test_digest_matches_manual_encoding(price, sqrt, ts, direction, size, chain_id):
    u = PriceUpdate(price, sqrt, ts, LastMove(ts, direction, size))
    assert digest(u, chain_id, ORACLE) == _manual_digest(u, chain_id, ORACLE)


def test_digest_binds_domain():
    u = _u()
    assert digest(u, 1, ORACLE) != digest(u, 8453, ORACLE)
    assert digest(u, 1, ORACLE) != digest(u, 1, "0x00000000000000000000000000000000000000a2")


@pytest.mark.parametrize(
    "kw",
    [
        dict(price=0),
        dict(price=2**128),
        dict(sqrt_price_x96=2**160),
        dict(timestamp=2**40),
        dict(last_move=LastMove(1_800_000_001, 1, 5)),  # newer than the update
        dict(last_move=LastMove(5, 2, 5)),
        dict(last_move=LastMove(5, 1, 2**16)),
        dict(last_move=LastMove(5, 0, 0)),  # timestamp without direction
        dict(last_move=LastMove(0, 1, 0)),
    ],
)
def test_price_update_range_checks(kw):
    with pytest.raises(ValueError):
        _u(**kw)


def test_signer_set_sorts_and_signs():
    s = SignerSet(list(reversed(KEYS)))
    addrs = [int(a, 16) for a in s.addresses]
    assert addrs == sorted(addrs)
    d = digest(_u(), 31337, ORACLE)
    sigs = s.sign(d)
    assert [Account._recover_hash(d, signature=x) for x in sigs] == s.addresses
    assert all(len(x) == 65 for x in sigs)
    assert len(s.sign(d, quorum=2)) == 2
    with pytest.raises(ValueError):
        SignerSet([KEYS[0], KEYS[0]])
    with pytest.raises(ValueError):
        s.sign(b"\x00" * 31)
