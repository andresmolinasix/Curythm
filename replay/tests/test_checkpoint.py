"""Checkpoint: canonical JSON, loaded only from the run's out dir and only with the manifest's sha256."""

import os

import pytest

from replay.exporter.checkpoint import STATE_VERSION, CheckpointError, load, save

SETTINGS = {"deviation_bps": 10.0, "heartbeat_s": 300, "latency_s": 1, "tie_rule": "auto"}


def state(**kw):
    s = {
        "bars": [[1_795_219_200 + i, "2712.34000000", "1.00010000"] for i in range(60)],
        "gap_counter": {"prev_ts": 1_795_219_259},
        "last_move": [1_795_219_250, -1, 7],
        "next_day": "2026-11-22",
        "pending_updates": [],
        "policy": {"last_push_price": 2_712 * 10**18, "last_push_ts": 1_795_219_100, "max_abs_change_bps": 0.1 + 0.2},
        "ref_gaps": 0,
        "segment": {"period_ms": 200, "offset_ms": 1_783_190_375_600},
        "settings": SETTINGS,
        "version": STATE_VERSION,
    }
    s.update(kw)
    return s


def test_roundtrip_is_exact_and_deterministic(tmp_path):
    a = save(state(), str(tmp_path), "2026-11-21")
    b = save(state(), str(tmp_path), "2026-11-21")
    assert a == b
    got = load(str(tmp_path), a.to_json(), SETTINGS)
    assert got == state()
    assert got["policy"]["max_abs_change_bps"] == 0.1 + 0.2  # float repr round-trips exactly


def test_sha_mismatch_refused(tmp_path):
    info = save(state(), str(tmp_path), "d")
    p = tmp_path / info.path
    p.write_bytes(p.read_bytes().replace(b'"ref_gaps":0', b'"ref_gaps":1'))
    with pytest.raises(CheckpointError, match="does not match"):
        load(str(tmp_path), info.to_json(), SETTINGS)


def test_outside_out_dir_refused(tmp_path):
    inner = tmp_path / "run"
    inner.mkdir()
    info = save(state(), str(tmp_path), "d")
    ref = info.to_json()
    ref["path"] = os.path.join("..", info.path)
    with pytest.raises(CheckpointError, match="not in the run's out dir"):
        load(str(inner), ref, SETTINGS)
    sub = inner / "sub"
    sub.mkdir()
    save(state(), str(sub), "d")
    ref2 = dict(ref, path="sub/" + info.path)
    with pytest.raises(CheckpointError, match="not in the run's out dir"):
        load(str(inner), ref2, SETTINGS)


def test_missing_file_settings_version_and_keys(tmp_path):
    info = save(state(), str(tmp_path), "d")
    with pytest.raises(CheckpointError, match="not found"):
        load(str(tmp_path), dict(info.to_json(), path="state-after-x.json"), SETTINGS)
    with pytest.raises(CheckpointError, match="different settings"):
        load(str(tmp_path), info.to_json(), dict(SETTINGS, latency_s=2))
    with pytest.raises(CheckpointError, match="version"):
        save(state(version=99), str(tmp_path), "d")
    bad = state()
    del bad["policy"]
    with pytest.raises(CheckpointError, match="misses"):
        save(bad, str(tmp_path), "d")


def test_nan_refused(tmp_path):
    with pytest.raises(ValueError):
        save(state(policy={"x": float("nan")}), str(tmp_path), "d")
