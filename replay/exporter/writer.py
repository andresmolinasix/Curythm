"""Deterministic writers: gzip JSONL day files and plain-JSON chunks for Forge's ``vm.parseJson``.

Day file ``events-<YYYY-MM-DD>.jsonl.gz``: one event per line, ``json.dumps(sort_keys=True, separators=(",", ":"))``,
gzip level 9 with ``mtime = 0`` and no file name in the header, so identical events give identical bytes.

JSON chunk ``chunks-<day>/chunk-<NNNNN>.json`` (``--json-chunk N``: at most N events per chunk). ``vm.parseJson``
decodes an array into ``struct[]`` only when every element has the same keys, so each chunk holds one homogeneous
array per kind plus the order::

    {"events":  [{"block", "index", "kind", "ts"}],        kind 0 = oracleUpdate, 1 = swap; index into its array
     "swaps":   [{"amount0", "amount1", "block", "fee", "liquidity", "logIndex", "sender", "sqrtPriceX96",
                  "tick", "ts", "txHash"}],
     "updates": [{"block", "lastMove": {"direction", "sizeBps", "timestamp"}, "price", "reason",
                  "sqrtPriceX96", "timestamp", "ts"}]}

Forge decodes object keys in alphabetical order, so the Solidity structs must declare their fields in that order.
Forge also infers types from values: ``sender`` (0x + 40 hex) decodes as ``address`` and ``txHash`` (0x + 64 hex) as
``bytes32``. Integers are full-precision JSON numbers (checked: Forge 1.10.1 decodes uint160 and negative int256).
An empty kind array is written as ``[]``.
"""

from __future__ import annotations

import gzip
import hashlib
import json
import os
from dataclasses import dataclass
from typing import Iterable

from .events import SWAP_KIND, UPDATE_KIND


def canonical_line(ev: dict) -> bytes:
    return (json.dumps(ev, sort_keys=True, separators=(",", ":"), ensure_ascii=True) + "\n").encode("ascii")


@dataclass(frozen=True)
class FileInfo:
    path: str  # relative to the output folder, with forward slashes
    bytes: int
    sha256: str

    def to_json(self) -> dict:
        return {"bytes": self.bytes, "path": self.path, "sha256": self.sha256}


def sha256_file(path: str, chunk: int = 1 << 20) -> tuple[int, str]:
    """(size, sha256 hex) of a file, streamed."""
    h, n = hashlib.sha256(), 0
    with open(path, "rb") as f:
        while b := f.read(chunk):
            h.update(b)
            n += len(b)
    return n, h.hexdigest()


def _info(out_dir: str, rel: str) -> FileInfo:
    n, h = sha256_file(os.path.join(out_dir, rel))
    return FileInfo(rel.replace(os.sep, "/"), n, h)


def write_day(events: Iterable[dict], out_dir: str, day: str) -> tuple[FileInfo, int]:
    """Write ``events-<day>.jsonl.gz``; returns its info and the event count."""
    rel = f"events-{day}.jsonl.gz"
    n = 0
    with open(os.path.join(out_dir, rel), "wb") as raw:
        with gzip.GzipFile(filename="", mode="wb", fileobj=raw, compresslevel=9, mtime=0) as gz:
            for ev in events:
                gz.write(canonical_line(ev))
                n += 1
    return _info(out_dir, rel), n


def read_day(path: str) -> list[dict]:
    with gzip.open(path, "rt", encoding="ascii") as f:
        return [json.loads(line) for line in f]


def _chunk_doc(events: list[dict]) -> dict:
    order, swaps, updates = [], [], []
    for ev in events:
        f = ev["fields"]
        if ev["kind"] == UPDATE_KIND:
            order.append({"block": ev["block"], "index": len(updates), "kind": 0, "ts": ev["ts"]})
            updates.append({**f, "block": ev["block"], "ts": ev["ts"]})
        elif ev["kind"] == SWAP_KIND:
            order.append({"block": ev["block"], "index": len(swaps), "kind": 1, "ts": ev["ts"]})
            swaps.append({**f, "block": ev["block"], "ts": ev["ts"]})
        else:
            raise ValueError(f"unknown kind {ev['kind']}")
    return {"events": order, "swaps": swaps, "updates": updates}


def write_chunks(events: list[dict], out_dir: str, day: str, chunk_events: int) -> list[FileInfo]:
    """Split a day into plain-JSON chunks of at most ``chunk_events`` events (an empty day gives one empty chunk)."""
    if chunk_events <= 0:
        raise ValueError("chunk size must be > 0")
    sub = f"chunks-{day}"
    os.makedirs(os.path.join(out_dir, sub), exist_ok=True)
    infos = []
    starts = range(0, max(len(events), 1), chunk_events)
    for k, i in enumerate(starts):
        rel = f"{sub}/chunk-{k:05d}.json"
        doc = _chunk_doc(events[i : i + chunk_events])
        with open(os.path.join(out_dir, rel), "wb") as f:
            f.write(json.dumps(doc, sort_keys=True, separators=(",", ":"), ensure_ascii=True).encode("ascii"))
        infos.append(_info(out_dir, rel))
    return infos
