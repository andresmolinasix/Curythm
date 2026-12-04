"""CLI: ``python -m replay.exporter <command>`` from the repo root.

* ``export``: days ``--from``..``--to`` in this process (one forward pass), optionally continuing from the
  checkpoint recorded in ``--state-from <previous manifest>``.
* ``days``: the same range, **one process per day**, chained through the checkpoints, then ``manifest.json`` merged.
  A day process that fails (memory included) stops the chain and is not retried.
* ``fixture``: a sub-day window from an aligned bar fixture (``test/fixtures/g1/ci_hour_bars.csv.gz``) and a swap
  file: the committed CI-hour replay fixture.
* ``merge``: merge per-process manifests into ``manifest.json``.
* ``chunk``: split an existing ``events-<day>.jsonl.gz`` into plain-JSON chunks for the Forge replay (H2). The chunks
  are a pure function of the events file, so a committed events file regenerates them byte for byte.

Paths: ``--out`` (or ``REPLAY_OUT``), ``--swaps`` (or ``REPLAY_SWAPS``), ``--binance-raw`` (or ``REPLAY_BINANCE_RAW``).
Sources are opened read-only. Full-history output belongs outside the repo.
"""

from __future__ import annotations

import argparse
import glob
import os
import subprocess
import sys

from keepers.oracle_updater.source import FixtureSource

from . import manifest as mf
from .pipeline import Config, export
from .writer import read_day, write_chunks


def _env_default(name: str):
    return os.environ.get(name) or None


def _common(p: argparse.ArgumentParser, binance: bool = True) -> None:
    p.add_argument("--pool", default="base_030")
    p.add_argument("--swaps", default=_env_default("REPLAY_SWAPS"), required=_env_default("REPLAY_SWAPS") is None)
    if binance:
        p.add_argument(
            "--binance-raw",
            default=_env_default("REPLAY_BINANCE_RAW"),
            required=_env_default("REPLAY_BINANCE_RAW") is None,
        )
    p.add_argument("--out", default=_env_default("REPLAY_OUT"), required=_env_default("REPLAY_OUT") is None)
    p.add_argument("--latency", type=int, default=1, help="keeper latency in seconds (0, 1, 2)")
    p.add_argument("--tie", default="auto", choices=["auto", "swaps-first", "update-first"])
    p.add_argument("--deviation-bps", type=float, default=10.0)
    p.add_argument("--heartbeat", type=int, default=300)
    p.add_argument("--json-chunk", type=int, default=None, help="also write plain-JSON chunks of N events")
    p.add_argument("--batch-size", type=int, default=8192)
    p.add_argument("--allow-empty-days", action="store_true")
    p.add_argument("--no-trace", action="store_true", help="skip tracemalloc (faster; no Python heap peak)")


def _config(a, binance_raw=None) -> Config:
    return Config(
        pool=a.pool,
        swaps_path=a.swaps,
        binance_raw_dir=binance_raw if binance_raw is not None else getattr(a, "binance_raw", None),
        out_dir=a.out,
        latency_s=a.latency,
        tie_rule=a.tie,
        deviation_bps=a.deviation_bps,
        heartbeat_s=a.heartbeat,
        json_chunk=a.json_chunk,
        batch_size=a.batch_size,
        allow_empty_days=a.allow_empty_days,
        trace_python=not a.no_trace,
    )


def _state_ref(manifest_path: str | None) -> dict | None:
    if not manifest_path:
        return None
    return mf.load(manifest_path)["days"][-1]["state_out"]


def _summary(man: dict) -> str:
    lines = []
    for d in man["days"]:
        m = d["run"]["memory"]
        lines.append(
            f"{d['day']} {d['weekday'][:3]} events={d['events']['total']} (updates {d['events']['oracleUpdate']}, "
            f"swaps {d['events']['swap']}) gaps={d['gaps']['runs']} clamped={d['clamped_alerts']} "
            f"out={d['outputs']['events']['bytes']} B sha256={d['outputs']['events']['sha256'][:16]}… "
            f"scanned={d['swaps_scan']['bytes_scanned']} B peak_rss={m['process_peak_rss_bytes']} B "
            f"py_peak={m['py_peak_bytes']} B ({d['run']['seconds']} s)"
        )
    return "\n".join(lines)


def cmd_export(a) -> int:
    days = mf.days_between(a.first, a.last)
    man = export(_config(a), days, state_ref=_state_ref(a.state_from))
    print(_summary(man))
    return 0


def cmd_days(a) -> int:
    days = mf.days_between(a.first, a.last)
    prev_manifest = a.state_from
    parts = []
    for d in days:
        argv = [sys.executable, "-m", "replay.exporter", "export", "--from", d, "--to", d]
        for flag, val in (
            ("--pool", a.pool),
            ("--swaps", a.swaps),
            ("--binance-raw", a.binance_raw),
            ("--out", a.out),
            ("--latency", a.latency),
            ("--tie", a.tie),
            ("--deviation-bps", a.deviation_bps),
            ("--heartbeat", a.heartbeat),
            ("--batch-size", a.batch_size),
        ):
            argv += [flag, str(val)]
        if a.json_chunk:
            argv += ["--json-chunk", str(a.json_chunk)]
        if a.allow_empty_days:
            argv.append("--allow-empty-days")
        if a.no_trace:
            argv.append("--no-trace")
        if prev_manifest:
            argv += ["--state-from", prev_manifest]
        r = subprocess.run(argv)
        if r.returncode != 0:
            print(
                f"day {d}: process exited with code {r.returncode}; stopping the chain. Not retried "
                f"(if the system stopped it for memory, report it).",
                file=sys.stderr,
            )
            return r.returncode
        prev_manifest = os.path.join(a.out, f"manifest-{d}_{d}.json")
        parts.append(mf.load(prev_manifest))
    merged = mf.merge(parts)
    from .pipeline import block_time_summary

    merged["block_time"] = block_time_summary(merged["days"])
    merged["chained_processes"] = True
    mf.write(merged, os.path.join(a.out, "manifest.json"))
    print(_summary(merged))
    return 0


def cmd_fixture(a) -> int:
    cfg = _config(a, binance_raw=None)
    man = export(cfg, [a.day], bars=FixtureSource(a.bars), window=(a.start_ts, a.end_ts))
    man["sources"].append(mf.source_entry(a.bars, "bars_fixture"))
    man["sources"].sort(key=lambda s: (s["role"], s["path"]))
    mf.write(man, os.path.join(a.out, f"manifest-{a.day}_{a.day}.json"))
    print(_summary(man))
    return 0


def cmd_chunk(a) -> int:
    name = os.path.basename(a.events)
    if not (name.startswith("events-") and name.endswith(".jsonl.gz")):
        raise SystemExit(f"{a.events}: expected events-<day>.jsonl.gz")
    day = name[len("events-") : -len(".jsonl.gz")]
    os.makedirs(a.out, exist_ok=True)
    infos = write_chunks(read_day(a.events), a.out, day, a.json_chunk)
    for i in infos:
        print(f"{i.path} {i.bytes} {i.sha256}")
    return 0


def cmd_merge(a) -> int:
    paths = sorted(glob.glob(os.path.join(a.out, "manifest-*_*.json")))
    merged = mf.merge([mf.load(p) for p in paths])
    from .pipeline import block_time_summary

    merged["block_time"] = block_time_summary(merged["days"])
    mf.write(merged, os.path.join(a.out, "manifest.json"))
    return 0


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(prog="python -m replay.exporter")
    sub = ap.add_subparsers(dest="cmd", required=True)

    e = sub.add_parser("export", help="export days in this process")
    _common(e)
    e.add_argument("--from", dest="first", required=True)
    e.add_argument("--to", dest="last", required=True)
    e.add_argument("--state-from", default=None, help="manifest of the previous day (continue its checkpoint)")
    e.set_defaults(fn=cmd_export)

    d = sub.add_parser("days", help="one process per day, chained by checkpoints")
    _common(d)
    d.add_argument("--from", dest="first", required=True)
    d.add_argument("--to", dest="last", required=True)
    d.add_argument("--state-from", default=None)
    d.set_defaults(fn=cmd_days)

    f = sub.add_parser("fixture", help="sub-day window from an aligned bar fixture")
    _common(f, binance=False)
    f.add_argument("--bars", required=True)
    f.add_argument("--day", required=True)
    f.add_argument("--start-ts", type=int, required=True)
    f.add_argument("--end-ts", type=int, required=True)
    f.set_defaults(fn=cmd_fixture)

    c = sub.add_parser("chunk", help="plain-JSON chunks from an existing events-<day>.jsonl.gz")
    c.add_argument("--events", required=True)
    c.add_argument("--out", required=True)
    c.add_argument("--json-chunk", type=int, required=True)
    c.set_defaults(fn=cmd_chunk)

    m = sub.add_parser("merge", help="merge manifest-*_*.json in --out into manifest.json")
    m.add_argument("--out", default=_env_default("REPLAY_OUT"), required=_env_default("REPLAY_OUT") is None)
    m.set_defaults(fn=cmd_merge)

    a = ap.parse_args(argv)
    return a.fn(a)


if __name__ == "__main__":
    sys.exit(main())
