"""The ``chunk`` CLI (H2): JSON chunks regenerated from a committed events file."""

from __future__ import annotations

import json
import os
import shutil

import pytest

from replay.exporter.__main__ import main
from replay.exporter.writer import read_day

FX = os.path.join(os.path.dirname(__file__), "..", "..", "test", "fixtures", "replay")


def _chunks(out, day):
    d = os.path.join(out, f"chunks-{day}")
    return [os.path.join(d, n) for n in sorted(os.listdir(d))]


@pytest.mark.parametrize("day,n", [("2026-11-21", 604), ("2026-09-22", 1690)])
def test_chunk_reproduces_events_in_order(tmp_path, day, n):
    events = os.path.join(FX, f"events-{day}.jsonl.gz")
    assert main(["chunk", "--events", events, "--out", str(tmp_path), "--json-chunk", "250"]) == 0
    files = _chunks(str(tmp_path), day)
    assert len(files) == -(-n // 250)
    original = read_day(events)
    seen = 0
    for f in files:
        doc = json.load(open(f))
        for ref in doc["events"]:
            e = original[seen]
            row = doc["updates" if ref["kind"] == 0 else "swaps"][ref["index"]]
            assert (ref["kind"] == 0) == (e["kind"] == "oracleUpdate")
            assert ref["ts"] == e["ts"] and ref["block"] == e["block"]
            assert row["ts"] == e["ts"]
            seen += 1
    assert seen == n


def test_chunk_is_deterministic(tmp_path):
    events = os.path.join(FX, "events-2026-11-21.jsonl.gz")
    a, b = tmp_path / "a", tmp_path / "b"
    for o in (a, b):
        main(["chunk", "--events", events, "--out", str(o), "--json-chunk", "100"])
    fa, fb = _chunks(str(a), "2026-11-21"), _chunks(str(b), "2026-11-21")
    assert [open(x, "rb").read() for x in fa] == [open(x, "rb").read() for x in fb]


def test_chunk_rejects_other_names(tmp_path):
    bad = tmp_path / "day.jsonl.gz"
    shutil.copy(os.path.join(FX, "events-2026-11-21.jsonl.gz"), bad)
    with pytest.raises(SystemExit):
        main(["chunk", "--events", str(bad), "--out", str(tmp_path / "o"), "--json-chunk", "10"])
