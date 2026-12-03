"""Oracle updates come from G1's code and match it: G1's replay on its CI hour, the A2 lastMove vectors, the 65,535
clamp, and an exact checkpoint round trip."""

import io
import json
import os

import pytest
from hypothesis import given
from hypothesis import strategies as st

from keepers.oracle_updater import replay as g1_replay
from keepers.oracle_updater.policy import PushPolicy
from keepers.oracle_updater.reference import MAX_SIZE_BPS
from keepers.oracle_updater.source import Bar, FixtureSource
from replay.exporter.oracle import OracleFeed
from replay.tests.synth import make_bars

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
CI_BARS = os.path.join(ROOT, "test", "fixtures", "g1", "ci_hour_bars.csv.gz")
A2_VECTORS = os.path.join(ROOT, "test", "fixtures", "a2", "lastmove_vectors.json")
CI_START = 1_795_240_801  # 2026-11-21 06:00:01, as G1's signed vectors


def as_tuple(u):
    return (u.timestamp, u.reason, u.price, u.sqrt_price_x96, u.last_move)


def test_matches_g1_replay_on_ci_hour():
    buf = io.StringIO()
    st_g1 = g1_replay.run(FixtureSource(CI_BARS), PushPolicy(), jsonl=buf, start_ts=CI_START)
    g1 = []
    for line in buf.getvalue().splitlines():
        r = json.loads(line)
        lm = r["lastMove"]
        g1.append((r["ts"], r["reason"], int(r["price"]), int(r["sqrtPriceX96"]), (lm["timestamp"], lm["direction"], lm["sizeBps"])))
    feed = OracleFeed()
    ours = [as_tuple(u) for u in feed.run(FixtureSource(CI_BARS), start_ts=CI_START)]
    assert ours == g1
    assert len(ours) == st_g1.pushes == 428
    assert feed.day["moves"] == st_g1.moves == 354
    assert sum(feed.day["reasons"].values()) == 428


def test_a2_vectors_last_move_carried_by_every_update():
    data = json.load(open(A2_VECTORS, encoding="utf-8"))
    assert data["moveBps"] == 5
    n_bars = 0
    for v in data["vectors"]:
        feed = OracleFeed(heartbeat_s=1)  # push every second so each bar's record is observable
        for b in v["bars"]:
            u = feed.push(Bar(b["ts"], b["close"], "1.00000000"))
            exp = (b["lastMove"]["timestamp"], b["lastMove"]["direction"], b["lastMove"]["sizeBps"])
            lm = feed.ref.last_move
            assert (lm.timestamp, lm.direction, lm.size_bps) == exp, (v["name"], b["ts"])
            assert u is not None and u.last_move == exp, (v["name"], b["ts"])
            if b["move"]:
                assert u.reason in ("first", "signal")
            n_bars += 1
    assert n_bars == 57  # the spec's count (lastmove_spec §9)


def test_clamp_path_caps_size_and_counts_alert(caplog):
    bars = make_bars(1_800_000_000, 30, seed=3, jumps={1_800_000_020: 1000.0})
    feed = OracleFeed()
    ups = list(feed.run(bars))
    sig = [u for u in ups if u.timestamp == 1_800_000_020]
    assert sig and sig[0].reason == "signal"
    assert sig[0].last_move == (1_800_000_020, 1, MAX_SIZE_BPS)
    assert feed.day["clamped"] == 1 and feed.ref.clamped == 1
    assert any("clamped" in r.message for r in caplog.records)


@given(cut=st.integers(min_value=1, max_value=499), seed=st.integers(min_value=0, max_value=50))
def test_snapshot_restore_continues_identically(cut, seed):
    bars = make_bars(1_800_000_000, 500, seed=seed, skip={1_800_000_100, 1_800_000_101, 1_800_000_350})
    a = OracleFeed()
    first = list(a.run(bars[:cut]))
    snap = json.loads(json.dumps(a.snapshot()))
    b = OracleFeed.restore(snap)
    rest_a = [as_tuple(u) for u in a.run(bars[cut:])]
    rest_b = [as_tuple(u) for u in b.run(bars[cut:])]
    assert rest_a == rest_b
    assert a.snapshot() == b.snapshot()
    full = [as_tuple(u) for u in OracleFeed().run(bars)]
    assert [as_tuple(u) for u in first] + rest_a == full


def test_restore_does_not_repeat_clamp_alerts(caplog):
    bars = make_bars(1_800_000_000, 40, seed=4, jumps={1_800_000_030: 0.001})
    a = OracleFeed()
    list(a.run(bars))
    caplog.clear()
    b = OracleFeed.restore(json.loads(json.dumps(a.snapshot())))
    assert not [r for r in caplog.records if "clamped" in r.message]
    assert b.ref.clamped == 1 and b.ref.last_move == a.ref.last_move


def test_warm_only_bars_do_not_push():
    bars = make_bars(1_800_000_000, 100, seed=5)
    feed = OracleFeed()
    ups = list(feed.run(bars, start_ts=1_800_000_060))
    assert ups[0].timestamp == 1_800_000_060 and ups[0].reason == "first"
    assert feed.day["bars"] == 40


@pytest.mark.parametrize("dev", [None, 10.0])
def test_policy_settings_flow_to_g1(dev):
    feed = OracleFeed(deviation_bps=dev, heartbeat_s=120)
    assert feed.policy.deviation_bps == dev and feed.policy.heartbeat_s == 120
