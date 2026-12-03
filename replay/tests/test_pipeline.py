"""End-to-end export on synthetic data: determinism, chained per-day processes equal one multi-day process, latency
and the tie rule, cross-midnight carry, the switch day, missing data, and the CLI with one process per day."""

import glob
import os
import subprocess
import sys

import pytest

from replay.exporter import manifest as mf
from replay.exporter.events import MAX_UPDATE_AGE_S, UPDATE_KIND
from replay.exporter.pipeline import Config, export
from replay.exporter.writer import read_day
from replay.tests.synth import (
    day_swaps_fifth,
    make_bars,
    make_swap,
    ts_2s,
    ts_fifth,
    write_binance_zip,
    write_parquet,
)

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))
D0 = "2026-11-20"  # Friday; 2026-11-21 is the Saturday
DAYS = ["2026-11-20", "2026-11-21", "2026-11-22"]
DS = mf.day_start(D0)


@pytest.fixture(scope="module")
def data(tmp_path_factory):
    d = tmp_path_factory.mktemp("data")
    swaps = []
    for k, day in enumerate(DAYS):
        swaps += day_swaps_fifth(mf.day_start(day), 150, seed=10 + k, start_index=1000 * k)
    sp = str(d / "swaps.parquet")
    write_parquet(sp, swaps)  # one row group, like base_030
    # Bars from the previous day's last minutes (warm-up) through the last day; one 3 s gap on day 2.
    bars = make_bars(DS - 300, 3 * 86_400 + 300, seed=7, skip={DS + 86_400 + 5000 + i for i in range(3)})
    return {"dir": d, "swaps_path": sp, "swaps": swaps, "bars": bars}


@pytest.fixture(scope="module")
def single(data, tmp_path_factory):
    """One 3-day single-process export shared by the tests that only read it."""
    out = tmp_path_factory.mktemp("single")
    return out, export(cfg(data, out, json_chunk=50), DAYS, bars=data["bars"])


def cfg(data, out, **kw):
    kw.setdefault("trace_python", False)  # tracemalloc is ~4.5x slower; one test below checks it
    return Config(pool="synthetic", swaps_path=data["swaps_path"], binance_raw_dir=None, out_dir=str(out), **kw)


def day_bytes(out):
    return {os.path.basename(p): open(p, "rb").read() for p in sorted(glob.glob(os.path.join(out, "events-*.jsonl.gz")))}


def comparable(day):
    d = mf.deterministic_view(day)
    d.pop("swaps_scan")  # chained processes rescan the swap file from its start
    return d


def test_two_runs_identical_bytes(data, single, tmp_path):
    a, ma = single
    b = tmp_path / "b"
    mb = export(cfg(data, b, json_chunk=50), DAYS, bars=data["bars"])
    files_a = sorted(os.path.relpath(p, a) for p in glob.glob(str(a / "**" / "*.*"), recursive=True))
    files_b = sorted(os.path.relpath(p, b) for p in glob.glob(str(b / "**" / "*.*"), recursive=True))
    assert files_a == files_b
    for rel in files_a:
        if rel.startswith("manifest"):
            continue
        assert (a / rel).read_bytes() == (b / rel).read_bytes(), rel
    assert mf.deterministic_view(ma) == mf.deterministic_view(mb)


def test_single_process_equals_chained_processes(data, single, tmp_path):
    single, ms = single
    chained = tmp_path / "chained"
    parts, ref = [], None
    for day in DAYS:
        m = export(cfg(data, chained, json_chunk=50), [day], state_ref=ref, bars=data["bars"])
        parts.append(m)
        ref = m["days"][-1]["state_out"]
    assert day_bytes(single) == day_bytes(chained)
    for p in ("state-after-2026-11-20.json", "state-after-2026-11-21.json", "state-after-2026-11-22.json"):
        assert (single / p).read_bytes() == (chained / p).read_bytes()
    merged = mf.merge(parts)
    assert [comparable(d) for d in merged["days"]] == [comparable(d) for d in ms["days"]]
    # Every later process rescans from the file start; the single pass does not.
    assert parts[2]["days"][0]["swaps_scan"]["bytes_scanned"] >= ms["days"][2]["swaps_scan"]["bytes_scanned"]


def test_manifest_contents(data, single):
    tmp_path, m = single
    assert m["settings"] == {
        "deviation_bps": 10.0,
        "heartbeat_s": 300,
        "keep_fresh_s": 0,
        "latency_s": 1,
        "move_bps": 5.0,
        "pool": "synthetic",
        "tie_resolved": "swaps-first",
        "tie_rule": "auto",
    }
    assert [d["saturday"] for d in m["days"]] == [False, True, False]
    assert m["days"][1]["gaps"]["runs"] == 1 and m["days"][1]["gaps"]["missing_seconds"] == 3
    assert m["days"][0]["gaps"]["runs"] == 0
    assert all(d["events"]["swap"] == 150 for d in m["days"])
    assert m["days"][0]["push_reasons"]["first"] == 1 and m["days"][1]["push_reasons"]["first"] == 0
    for d in m["days"]:
        ev = d["outputs"]["events"]
        assert (ev["bytes"], ev["sha256"]) == mf.sha256_file(os.path.join(tmp_path, ev["path"]))
        assert d["events"]["oracleUpdate"] == sum(d["push_reasons"].values()) + d["updates_carried_in"] - d["updates_carried_out"]
        mem = d["run"]["memory"]
        assert mem["py_peak_bytes"] is None and mem["process_peak_rss_bytes"] > 0
        assert d["swaps_scan"]["file_bytes"] == os.path.getsize(data["swaps_path"])
    assert m["days"][0]["swaps_scan"]["bytes_scanned"] > 0
    assert m["block_time"]["segments"] == [{"first_day": D0, "offset_ms": 1_783_190_375_600, "period_ms": 200}]
    assert m["block_time"]["switches"] == []
    assert [s["role"] for s in m["sources"]] == ["swaps"]


def test_python_heap_peak_recorded(data, tmp_path):
    m = export(cfg(data, tmp_path, trace_python=True), [D0], bars=data["bars"])
    assert m["days"][0]["run"]["memory"]["py_peak_bytes"] > 0


# Every tie mode under both block times is covered fast in test_events.py; here each latency once end to end, plus
# the two explicit modes at latency 1.
@pytest.mark.parametrize(
    "latency,tie", [(0, "auto"), (1, "auto"), (2, "auto"), (1, "swaps-first"), (1, "update-first")]
)
def test_events_valid_for_latency_and_tie(data, tmp_path, latency, tie):
    export(cfg(data, tmp_path, latency_s=latency, tie_rule=tie), DAYS[:1], bars=data["bars"])
    rule = {"auto": "update-first" if latency == 0 else "swaps-first"}.get(tie, tie)
    prev = None
    for day in DAYS[:1]:
        ds = mf.day_start(day)
        evs = read_day(str(tmp_path / f"events-{day}.jsonl.gz"))
        for e in evs:
            assert ds <= e["ts"] < ds + 86_400
            if e["kind"] == UPDATE_KIND:
                t = e["fields"]["timestamp"]
                assert t + latency <= e["ts"] <= t + MAX_UPDATE_AGE_S
                assert e["ts"] - (t + latency) < 1  # 0.2 s blocks: the update's own second
            if prev is not None:
                assert (prev["block"], prev["ts"]) <= (e["block"], e["ts"])
                if prev["block"] == e["block"] and prev["kind"] != e["kind"]:
                    first = UPDATE_KIND if rule == "update-first" else "swap"
                    assert prev["kind"] == first
            prev = e


def test_update_carried_across_midnight(data, tmp_path):
    # Latency 2: updates observed in the last two seconds of a day are executed in the next day's blocks.
    jump_ts = DS + 86_400 - 1
    bars = [b for b in data["bars"]]
    i = next(k for k, b in enumerate(bars) if b.ts == jump_ts)
    from keepers.oracle_updater.source import Bar

    e = float(bars[i - 1].eth_close) * 1.01
    bars[i] = Bar(jump_ts, f"{e:.2f}", bars[i].usdc_close)  # a signal in the last second of day 1
    m = export(cfg(data, tmp_path, latency_s=2), DAYS[:2], bars=bars)
    assert m["days"][0]["updates_carried_out"] >= 1
    assert m["days"][1]["updates_carried_in"] == m["days"][0]["updates_carried_out"]
    day2 = read_day(str(tmp_path / f"events-{DAYS[1]}.jsonl.gz"))
    carried = [x for x in day2 if x["kind"] == UPDATE_KIND and x["fields"]["timestamp"] == jump_ts]
    assert carried and carried[0]["fields"]["reason"] == "signal" and carried[0]["ts"] == jump_ts + 2


def test_switch_day(tmp_path):
    day = "2026-11-05"
    ds = mf.day_start(day)
    sw = 53_556_128
    pre = [b for b in range(53_523_728, 53_555_458, 211)] + [53_555_457]
    post = [b for b in range(53_556_990, 53_960_000, 1201)]
    swaps = [make_swap(b, 1, ts_2s(b), i) for i, b in enumerate(pre)]
    swaps += [make_swap(b, 1, ts_fifth(b), 10_000 + i) for i, b in enumerate(post)]
    swaps = [s for s in swaps if ds <= s.ts < ds + 86_400]
    sp = str(tmp_path / "s.parquet")
    write_parquet(sp, swaps)
    bars = make_bars(ds - 120, 86_400 + 120, seed=11)
    for latency in (1,):  # latencies 0/1/2 on a switch timeline: test_events.py::test_switch_day_order
        out = tmp_path / f"o{latency}"
        m = export(Config("synthetic", sp, None, str(out), latency_s=latency, trace_python=False), [day], bars=bars)
        bt = m["block_time"]
        assert len(bt["switches"]) == 1
        s = bt["switches"][0]
        assert s["switch_block"] == sw and s["switch_block_derived"] and s["uncertain_window_exclusive"] == [53_555_457, 53_556_990]
        assert [x["period_ms"] for x in bt["segments"]] == [2000, 200]
        assert m["days"][0]["block_time"]["updates_in_uncertain_window"] > 0
        evs = read_day(str(out / f"events-{day}.jsonl.gz"))
        assert [e["block"] for e in evs] == sorted(e["block"] for e in evs)
        assert [e["ts"] for e in evs] == sorted(e["ts"] for e in evs)
        assert sum(e["kind"] == "swap" for e in evs) == len(swaps)


def test_missing_swap_day_fails_loudly(data, tmp_path):
    with pytest.raises(ValueError, match="no swaps on"):
        export(cfg(data, tmp_path), ["2026-11-25"], bars=make_bars(mf.day_start("2026-11-25") - 60, 200))


def test_missing_bar_day_fails_loudly(data, tmp_path):
    with pytest.raises(ValueError, match="no Binance bars"):
        export(cfg(data, tmp_path), [D0], bars=data["bars"][:200])


def test_missing_binance_file_fails_loudly(data, tmp_path):
    c = Config("synthetic", data["swaps_path"], str(tmp_path / "empty"), str(tmp_path / "out"), trace_python=False)
    with pytest.raises(FileNotFoundError, match="missing Binance day file"):
        export(c, [D0])


def test_checkpoint_must_continue_the_next_day(data, tmp_path):
    m = export(cfg(data, tmp_path), [D0], bars=data["bars"])
    with pytest.raises(ValueError, match="continues"):
        export(cfg(data, tmp_path), [DAYS[2]], state_ref=m["days"][0]["state_out"], bars=data["bars"])


def _zips(data, raw):
    raw.mkdir()
    by_day = {}
    for b in data["bars"]:
        by_day.setdefault(mf.day_of(b.ts - 1), []).append(b)  # a zip holds the bars that open in that day
    for day, bs in by_day.items():
        write_binance_zip(str(raw / f"ETHUSDT-1s-{day}.zip"), bs, "eth")
        write_binance_zip(str(raw / f"USDCUSDT-1s-{day}.zip"), bs, "usdc")


def test_cli_one_process_per_day_equals_single_process(data, single, tmp_path):
    mem_single = single
    raw = tmp_path / "raw"
    _zips(data, raw)
    days = DAYS[:2]
    common = ["--pool", "synthetic", "--swaps", data["swaps_path"], "--binance-raw", str(raw), "--json-chunk", "100", "--no-trace"]
    env = dict(os.environ, PYTHONPATH=ROOT)
    r1 = subprocess.run(
        [sys.executable, "-m", "replay.exporter", "days", "--from", days[0], "--to", days[-1], "--out", str(tmp_path / "per_day"), *common],
        cwd=ROOT, env=env, capture_output=True, text=True,
    )
    assert r1.returncode == 0, r1.stderr
    r2 = subprocess.run(
        [sys.executable, "-m", "replay.exporter", "export", "--from", days[0], "--to", days[-1], "--out", str(tmp_path / "single"), *common],
        cwd=ROOT, env=env, capture_output=True, text=True,
    )
    assert r2.returncode == 0, r2.stderr
    assert day_bytes(tmp_path / "per_day") == day_bytes(tmp_path / "single")
    merged = mf.load(str(tmp_path / "per_day" / "manifest.json"))
    single = mf.load(str(tmp_path / "single" / f"manifest-{days[0]}_{days[-1]}.json"))
    assert [comparable(d) for d in merged["days"]] == [comparable(d) for d in single["days"]]
    assert {s["sha256"] for s in merged["sources"]} == {s["sha256"] for s in single["sources"]}
    roles = sorted({s["role"] for s in merged["sources"]})
    assert roles == ["binance_ethusdt", "binance_usdcusdt", "swaps"]
    # Same bars as the in-memory run (its first two days).
    mem_dir, mem = mem_single
    mem_files = {k: v for k, v in day_bytes(mem_dir).items() if any(d in k for d in days)}
    assert mem_files == day_bytes(tmp_path / "single")
    assert all(d["unmatched_seconds"] == 0 for d in single["days"])
    assert mem["days"][1]["gaps"] == single["days"][1]["gaps"]


def test_cli_stops_on_failure_without_retry(data, tmp_path):
    env = dict(os.environ, PYTHONPATH=ROOT)
    r = subprocess.run(
        [sys.executable, "-m", "replay.exporter", "days", "--from", DAYS[0], "--to", DAYS[1], "--out", str(tmp_path / "o"),
         "--swaps", data["swaps_path"], "--binance-raw", str(tmp_path / "nothing")],
        cwd=ROOT, env=env, capture_output=True, text=True,
    )
    assert r.returncode != 0
    assert r.stderr.count("Not retried") == 1
    assert "day 2026-11-20: process exited" in r.stderr
    assert "2026-11-21" not in r.stderr  # the second day's process never started
