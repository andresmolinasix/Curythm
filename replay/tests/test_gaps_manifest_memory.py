"""Gap counting, manifest helpers and memory sampling."""

import hashlib

import pytest
from hypothesis import given
from hypothesis import strategies as st

from replay.exporter import manifest as mf
from replay.exporter.gaps import BUCKETS, GapCounter, bucket
from replay.exporter.memory import DayMemory


def test_buckets():
    assert [bucket(k) for k in (1, 2, 5, 6, 60, 61, 3600)] == ["1", "2-5", "2-5", "6-60", "6-60", ">60", ">60"]
    with pytest.raises(ValueError):
        bucket(0)


def test_counter_runs_and_outages():
    g = GapCounter()
    for t in [100, 101, 103, 107, 108, 200, 201]:  # gaps: 1 (102), 3 (104-106), 91 (109-199)
        g.feed(t)
    assert (g.runs, g.missing_seconds) == (3, 95)
    assert g.by_length == {"1": 1, "2-5": 1, "6-60": 0, ">60": 1}
    assert g.outages == [[109, 91]]
    with pytest.raises(ValueError):
        g.feed(201)


def test_gap_across_midnight_counted_in_new_day():
    g = GapCounter()
    g.feed(86_398)
    g.reset_counts()
    g.feed(86_401)
    assert g.to_json() == {"by_length": {"1": 0, "2-5": 1, "6-60": 0, ">60": 0}, "missing_seconds": 2, "outages": [], "runs": 1}


@given(st.lists(st.integers(min_value=1, max_value=100), min_size=1, max_size=200))
def test_fuzz_missing_seconds_add_up(deltas):
    g, t = GapCounter(), 0
    g.feed(t)
    for d in deltas:
        t += d
        g.feed(t)
    assert g.missing_seconds == sum(d - 1 for d in deltas)
    assert g.runs == sum(1 for d in deltas if d > 1) == sum(g.by_length[b] for b in BUCKETS)


def test_days_and_weekday():
    assert mf.weekday("2026-11-21") == {"saturday": True, "weekday": "Saturday"}
    assert mf.weekday("2026-09-22") == {"saturday": False, "weekday": "Tuesday"}
    assert mf.days_between("2026-11-16", "2026-11-22")[0] == "2026-11-16"
    assert len(mf.days_between("2026-11-16", "2026-11-22")) == 7
    assert mf.day_start("2026-11-05") == 1_793_836_800
    assert mf.day_of(1_793_836_800 + 86_399) == "2026-11-05"
    with pytest.raises(ValueError):
        mf.days_between("2026-11-02", "2026-11-01")


def test_source_entry_checksum(tmp_path):
    p = tmp_path / "x.bin"
    p.write_bytes(b"abc" * 1000)
    e = mf.source_entry(str(p), "swaps")
    assert e["bytes"] == 3000 and e["sha256"] == hashlib.sha256(b"abc" * 1000).hexdigest() and e["role"] == "swaps"


def test_deterministic_view_and_merge():
    s = {"latency_s": 1}
    a = mf.new("base_030", s, [{"role": "swaps", "path": "p", "bytes": 1, "sha256": "x"}])
    a["days"] = [{"day": "2026-11-16", "run": {"memory": 1}}]
    b = mf.new("base_030", s, [{"role": "eth", "path": "q", "bytes": 1, "sha256": "y"}])
    b["days"] = [{"day": "2026-11-17", "run": {"memory": 2}}]
    m = mf.merge([a, b])
    assert [d["day"] for d in m["days"]] == ["2026-11-16", "2026-11-17"]
    assert [x["role"] for x in m["sources"]] == ["eth", "swaps"]
    assert mf.deterministic_view(m)["days"] == [{"day": "2026-11-16"}, {"day": "2026-11-17"}]
    c = mf.new("base_030", {"latency_s": 2}, [])
    with pytest.raises(ValueError, match="different settings"):
        mf.merge([a, c])
    d = mf.new("base_030", s, [])
    d["days"] = [{"day": "2026-11-19"}]
    with pytest.raises(ValueError, match="contiguous"):
        mf.merge([a, b, d])
    with pytest.raises(ValueError):
        mf.merge([])
    assert mf.dumps(m) == mf.dumps(mf.merge([a, b]))


def test_memory_sampling():
    m = DayMemory()
    m.start()
    blob = [bytes(1000) for _ in range(2000)]  # ~2 MB on the Python heap
    m.sample()
    r = m.finish()
    del blob
    assert r["py_peak_bytes"] >= 2_000_000
    assert r["process_peak_rss_bytes"] >= r["rss_peak_bytes"] > 0
    assert set(r) == {"arrow_peak_bytes", "process_peak_rss_bytes", "py_peak_bytes", "rss_peak_bytes"}
