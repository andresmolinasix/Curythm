"""The committed CI-hour replay fixture (test/fixtures/replay/) regenerates byte for byte from its committed inputs,
and its oracle updates are exactly G1's pushes for that hour."""

import io
import json
import os
import shutil

from keepers.oracle_updater import replay as g1_replay
from keepers.oracle_updater.policy import PushPolicy
from keepers.oracle_updater.source import FixtureSource
from replay.exporter import manifest as mf
from replay.exporter.__main__ import main
from replay.exporter.writer import read_day

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
FIX = os.path.join(ROOT, "test", "fixtures", "replay")
BARS = os.path.join(ROOT, "test", "fixtures", "g1", "ci_hour_bars.csv.gz")
SWAPS = os.path.join(FIX, "ci_hour_swaps.parquet")
DAY, START, END = "2026-11-21", 1_795_240_801, 1_795_244_401
FILES = ("events-2026-11-21.jsonl.gz", "state-after-2026-11-21.json")


def test_fixture_regenerates_byte_for_byte(tmp_path):
    out = tmp_path / "fx"
    rc = main(
        ["fixture", "--pool", "base_030", "--swaps", SWAPS, "--out", str(out), "--bars", BARS, "--day", DAY,
         "--start-ts", str(START), "--end-ts", str(END), "--latency", "1", "--no-trace"]
    )
    assert rc == 0
    for f in FILES:
        assert (out / f).read_bytes() == open(os.path.join(FIX, f), "rb").read(), f
    name = f"manifest-{DAY}_{DAY}.json"
    assert mf.deterministic_view(mf.load(str(out / name))) == mf.deterministic_view(mf.load(os.path.join(FIX, name)))


def test_fixture_updates_are_g1_pushes():
    buf = io.StringIO()
    g1_replay.run(FixtureSource(BARS), PushPolicy(), jsonl=buf, start_ts=START)
    g1 = [json.loads(x) for x in buf.getvalue().splitlines()]
    evs = read_day(os.path.join(FIX, FILES[0]))
    ups = [e["fields"] for e in evs if e["kind"] == "oracleUpdate"]
    assert len(ups) == len(g1) == 428
    for u, r in zip(ups, g1):
        assert (u["timestamp"], u["reason"], u["price"], u["sqrtPriceX96"], u["lastMove"]) == (
            r["ts"], r["reason"], int(r["price"]), int(r["sqrtPriceX96"]), r["lastMove"]
        )
    assert sum(e["kind"] == "swap" for e in evs) == 176


def test_fixture_manifest_records_settings_and_sources():
    m = mf.load(os.path.join(FIX, f"manifest-{DAY}_{DAY}.json"))
    assert m["pool"] == "base_030"
    assert m["settings"]["latency_s"] == 1 and m["settings"]["tie_resolved"] == "swaps-first"
    assert m["settings"]["heartbeat_s"] == 300 and m["settings"]["deviation_bps"] == 10.0 and m["settings"]["move_bps"] == 5.0
    for s in m["sources"]:
        assert not os.path.isabs(s["path"])  # no machine paths in a committed fixture
        assert (s["bytes"], s["sha256"]) == mf.sha256_file(os.path.join(ROOT, s["path"]))
    d = m["days"][0]
    assert d["saturday"] is True and d["window"] == [START, END]
    ev = d["outputs"]["events"]
    assert (ev["bytes"], ev["sha256"]) == mf.sha256_file(os.path.join(FIX, ev["path"]))
    total = sum(os.path.getsize(os.path.join(FIX, f)) for f in os.listdir(FIX) if os.path.isfile(os.path.join(FIX, f)))
    assert total < 200_000


def test_fixture_chunks_on_demand(tmp_path):
    # The plain-JSON chunks for H2 are regenerated on demand (not committed; see the fixture README).
    shutil.copy(SWAPS, tmp_path / "s.parquet")
    rc = main(
        ["fixture", "--pool", "base_030", "--swaps", str(tmp_path / "s.parquet"), "--out", str(tmp_path / "o"), "--bars", BARS,
         "--day", DAY, "--start-ts", str(START), "--end-ts", str(END), "--json-chunk", "250", "--no-trace"]
    )
    assert rc == 0
    chunks = sorted(os.listdir(tmp_path / "o" / f"chunks-{DAY}"))
    assert chunks == ["chunk-00000.json", "chunk-00001.json", "chunk-00002.json"]
    n = sum(len(json.load(open(tmp_path / "o" / f"chunks-{DAY}" / c))["events"]) for c in chunks)
    assert n == 604
