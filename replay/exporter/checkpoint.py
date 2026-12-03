"""State checkpoint between per-day processes (one day per process; push state carries across days).

After its day, a process writes ``state-after-<day>.json`` into the run's out dir and records its path, size and
sha256 in that day's manifest entry (``state_out``). The next day's process loads it only from the same out dir and
only if the sha256 matches the manifest. The state is plain data, so it is JSON (canonical: sorted keys, no spaces;
floats round-trip exactly through ``repr``):

* ``bars``: the last ``WINDOW`` (60) aligned bars ``[ts, eth_close, usdc_close]`` as exact decimal strings. Feeding
  them to a fresh G1 ``ReferenceState`` rebuilds its median window and previous close with its public API only;
  ``last_move`` and ``ref_gaps`` are then restored on top (the re-fed bars may re-detect older moves);
* ``policy``: the G1 ``PushPolicy`` fields;
* ``pending_updates``: updates observed in this day whose block falls in the next day;
* ``segment``: the last block-time segment (prior for the next day's fit);
* ``gap_counter``: ``prev_ts`` of the 1 s grid, so a gap across midnight is counted once;
* ``settings``: must equal the next process's settings, or loading fails.
"""

from __future__ import annotations

import json
import os

from .writer import FileInfo, sha256_file

STATE_VERSION = 1
REQUIRED = (
    "bars",
    "gap_counter",
    "last_move",
    "next_day",
    "pending_updates",
    "policy",
    "ref_gaps",
    "segment",
    "settings",
    "version",
)


class CheckpointError(ValueError):
    pass


def _dumps(state: dict) -> bytes:
    return json.dumps(state, sort_keys=True, separators=(",", ":"), ensure_ascii=True, allow_nan=False).encode("ascii")


def save(state: dict, out_dir: str, day: str) -> FileInfo:
    missing = [k for k in REQUIRED if k not in state]
    if missing:
        raise CheckpointError(f"state misses {missing}")
    if state["version"] != STATE_VERSION:
        raise CheckpointError("wrong state version")
    rel = f"state-after-{day}.json"
    with open(os.path.join(out_dir, rel), "wb") as f:
        f.write(_dumps(state))
    n, h = sha256_file(os.path.join(out_dir, rel))
    return FileInfo(rel, n, h)


def load(out_dir: str, ref: dict, settings: dict) -> dict:
    """Load the checkpoint ``ref`` (``{"path", "bytes", "sha256"}`` from the previous day's manifest) from ``out_dir``.
    Refuses paths outside ``out_dir``, a size or sha256 mismatch, a different state version, or different settings."""
    root = os.path.realpath(out_dir)
    path = os.path.realpath(os.path.join(root, ref["path"]))
    if os.path.commonpath([root, path]) != root or os.path.dirname(path) != root:
        raise CheckpointError(f"checkpoint {ref['path']!r} is not in the run's out dir")
    if not os.path.isfile(path):
        raise CheckpointError(f"checkpoint {ref['path']!r} not found")
    n, h = sha256_file(path)
    if (n, h) != (ref["bytes"], ref["sha256"]):
        raise CheckpointError(f"checkpoint {ref['path']!r} does not match the manifest (size or sha256)")
    with open(path, "rb") as f:
        state = json.loads(f.read())
    if state.get("version") != STATE_VERSION:
        raise CheckpointError("wrong state version")
    missing = [k for k in REQUIRED if k not in state]
    if missing:
        raise CheckpointError(f"state misses {missing}")
    if state["settings"] != settings:
        raise CheckpointError("checkpoint was written with different settings")
    return state
