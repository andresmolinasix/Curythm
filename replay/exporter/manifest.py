"""Manifest of an export: sources (path, size, sha256), push and placement settings, block-time segments, and per-day
results (weekday, Saturday flag, event counts, gaps, outputs with sha256 and size, bytes scanned, peak memory).

Everything is deterministic for the same inputs and settings except the ``run`` objects (peak memory, wall time,
interpreter and library versions, git commit). ``deterministic_view`` drops them; the determinism tests compare that.
"""

from __future__ import annotations

import datetime as dt
import json
import os
from typing import Iterable

from . import FORMAT_VERSION
from .writer import sha256_file

DAY_S = 86_400
WEEKDAYS = ("Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday")


def day_start(day: str) -> int:
    """UTC midnight of ``YYYY-MM-DD`` as a unix second."""
    d = dt.date.fromisoformat(day)
    return int(dt.datetime(d.year, d.month, d.day, tzinfo=dt.timezone.utc).timestamp())


def day_of(ts: int) -> str:
    return dt.datetime.fromtimestamp(ts, dt.timezone.utc).date().isoformat()


def days_between(first: str, last: str) -> list[str]:
    """Inclusive list of days."""
    a, b = dt.date.fromisoformat(first), dt.date.fromisoformat(last)
    if b < a:
        raise ValueError("last day before first day")
    return [(a + dt.timedelta(days=i)).isoformat() for i in range((b - a).days + 1)]


def weekday(day: str) -> dict:
    """Weekday and the Saturday flag. H4 never draws elasticity conclusions from a Saturday alone (2026-11-21)."""
    w = dt.date.fromisoformat(day).weekday()
    return {"saturday": w == 5, "weekday": WEEKDAYS[w]}


REPO_ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), "..", ".."))


def display_path(path: str) -> str:
    """Repo-relative for files inside the repo (committed fixtures carry no machine paths), else absolute."""
    a = os.path.abspath(path)
    try:
        inside = os.path.commonpath([a, REPO_ROOT]) == REPO_ROOT
    except ValueError:  # different drives
        inside = False
    return (os.path.relpath(a, REPO_ROOT) if inside else a).replace("\\", "/")


def source_entry(path: str, role: str) -> dict:
    n, h = sha256_file(path)
    return {"bytes": n, "path": display_path(path), "role": role, "sha256": h}


def dumps(obj) -> bytes:
    return (json.dumps(obj, sort_keys=True, indent=2, ensure_ascii=True) + "\n").encode("ascii")


def write(obj, path: str) -> None:
    with open(path, "wb") as f:
        f.write(dumps(obj))


def load(path: str) -> dict:
    with open(path, "rb") as f:
        return json.loads(f.read())


def deterministic_view(obj):
    """Copy without any ``run`` key (memory, timing, versions)."""
    if isinstance(obj, dict):
        return {k: deterministic_view(v) for k, v in obj.items() if k != "run"}
    if isinstance(obj, list):
        return [deterministic_view(v) for v in obj]
    return obj


def new(pool: str, settings: dict, sources: Iterable[dict]) -> dict:
    return {
        "days": [],
        "format_version": FORMAT_VERSION,
        "pool": pool,
        "settings": dict(settings),
        "sources": sorted(sources, key=lambda s: (s["role"], s["path"])),
    }


def merge(manifests: list[dict]) -> dict:
    """Combine the manifests of consecutive per-day processes into one: same pool and settings required; sources are
    unioned; days are concatenated in order and must be contiguous."""
    if not manifests:
        raise ValueError("nothing to merge")
    base = manifests[0]
    for m in manifests[1:]:
        for k in ("pool", "settings", "format_version"):
            if m[k] != base[k]:
                raise ValueError(f"cannot merge manifests with different {k}")
    srcs = {(s["role"], s["path"]): s for m in manifests for s in m["sources"]}
    days = [d for m in manifests for d in m["days"]]
    names = [d["day"] for d in days]
    if names != days_between(names[0], names[-1]):
        raise ValueError(f"days not contiguous: {names}")
    out = new(base["pool"], base["settings"], srcs.values())
    out["days"] = days
    return out
