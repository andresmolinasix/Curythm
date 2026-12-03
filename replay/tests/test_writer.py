"""Deterministic day files and JSON chunks."""

import gzip
import hashlib
import json

import pytest

from replay.exporter.events import OracleUpdate, merge, place
from replay.exporter.blocks import Timeline, fit
from replay.exporter.writer import read_day, sha256_file, write_chunks, write_day
from replay.tests.synth import make_swap, ts_fifth


def sample_events():
    tl = Timeline(fit([(b, ts_fifth(b)) for b in range(60_000_000, 60_000_300, 3)]))
    swaps = [make_swap(b, 1, ts_fifth(b), i) for i, b in enumerate(range(60_000_000, 60_000_300, 3))]
    t0 = ts_fifth(60_000_000)
    ups = [OracleUpdate(t0 + k, 3 * 10**21 + k, 2**150 + k, (t0 + k, -1, 65_535), "signal") for k in range(0, 60, 7)]
    return merge(place(ups, tl, 1), swaps, tl, "swaps-first")


def test_day_file_is_byte_identical_across_runs(tmp_path):
    evs = sample_events()
    a, b = tmp_path / "a", tmp_path / "b"
    a.mkdir()
    b.mkdir()
    ia, na = write_day(evs, str(a), "2026-11-21")
    ib, nb = write_day(list(evs), str(b), "2026-11-21")
    assert na == nb == len(evs)
    assert (a / ia.path).read_bytes() == (b / ib.path).read_bytes()
    assert ia == ib and ia.sha256 == hashlib.sha256((a / ia.path).read_bytes()).hexdigest()
    raw = (a / ia.path).read_bytes()
    assert raw[4:8] == b"\x00\x00\x00\x00"  # gzip mtime 0
    assert raw[3] & 0x08 == 0  # no file name in the header
    assert read_day(str(a / ia.path)) == evs


def test_lines_are_canonical(tmp_path):
    evs = sample_events()
    info, _ = write_day(evs, str(tmp_path), "d")
    with gzip.open(tmp_path / info.path, "rt", encoding="ascii") as f:
        lines = f.read().splitlines()
    assert lines[0] == json.dumps(evs[0], sort_keys=True, separators=(",", ":"))
    assert all(" " not in ln for ln in lines)


@pytest.mark.parametrize("n", [1, 7, 1000])
def test_chunks_roundtrip(tmp_path, n):
    evs = sample_events()
    infos = write_chunks(evs, str(tmp_path), "2026-11-21", n)
    assert len(infos) == -(-len(evs) // n)
    rebuilt = []
    for info in infos:
        assert info.bytes == len((tmp_path / info.path).read_bytes())
        assert (info.bytes, info.sha256) == sha256_file(str(tmp_path / info.path))
        doc = json.loads((tmp_path / info.path).read_text())
        assert sorted(doc) == ["events", "swaps", "updates"]
        assert len(doc["events"]) <= n
        for arr in (doc["swaps"], doc["updates"], doc["events"]):
            assert len({tuple(sorted(x)) for x in arr}) <= 1  # homogeneous: decodable as struct[]
        for o in doc["events"]:
            src = doc["updates" if o["kind"] == 0 else "swaps"][o["index"]]
            fields = {k: v for k, v in src.items() if k not in ("block", "ts")}
            rebuilt.append({"block": o["block"], "fields": fields, "kind": "oracleUpdate" if o["kind"] == 0 else "swap", "ts": o["ts"]})
            assert src["block"] == o["block"] and src["ts"] == o["ts"]
    assert rebuilt == evs


def test_empty_day_gives_one_empty_chunk(tmp_path):
    (info,) = write_chunks([], str(tmp_path), "2026-01-01", 10)
    assert json.loads((tmp_path / info.path).read_text()) == {"events": [], "swaps": [], "updates": []}
    with pytest.raises(ValueError):
        write_chunks([], str(tmp_path), "x", 0)


def test_unknown_kind_rejected(tmp_path):
    with pytest.raises(ValueError, match="unknown kind"):
        write_chunks([{"block": 1, "fields": {}, "kind": "mint", "ts": 1}], str(tmp_path), "d", 5)
