#!/usr/bin/env bash
# Prepares the Forge replay inputs (H2) in replay/out/ (git-ignored). Run from the repo root, then
#   REPLAY_LATENCY_S=<latency> FOUNDRY_PROFILE=replay forge test
# Usage: bash replay/ci_replay.sh [latency_s]   (keeper latency: 0, 1 (default) or 2)
# Set PYTHON for the interpreter (default python3; on Windows python).
set -euo pipefail
PY="${PYTHON:-python3}"
LAT="${1:-1}"
case "$LAT" in 0|1|2) ;; *) echo "latency must be 0, 1 or 2 (got $LAT)" >&2; exit 2 ;; esac
FX=test/fixtures/replay

# The CI hour (2026-11-21 06:00:01-07:00:01 UTC, Saturday), exported at the requested latency from the committed
# G1 bars and swaps (H1 `fixture` command), with plain-JSON chunks of 250 events.
OUT="replay/out/ci-hour-l$LAT"
rm -rf "$OUT"
"$PY" -m replay.exporter fixture --pool base_030 --swaps "$FX/ci_hour_swaps.parquet" --out "$OUT" \
  --bars test/fixtures/g1/ci_hour_bars.csv.gz --day 2026-11-21 --start-ts 1795240801 --end-ts 1795244401 \
  --latency "$LAT" --json-chunk 250 --no-trace
if [ "$LAT" = 1 ]; then
  # Same inputs as the committed fixture: the regenerated events file must be byte-identical.
  cmp "$OUT/events-2026-11-21.jsonl.gz" "$FX/events-2026-11-21.jsonl.gz"
fi

# A full calm day (2026-09-22, 1,690 events): committed at latency 1 s (the Binance data isn't in the repo), so it is
# chunked from the committed events file; its latency is checked by the Forge test from the committed manifest.
rm -rf replay/out/day-2026-09-22
"$PY" -m replay.exporter chunk --events "$FX/events-2026-09-22.jsonl.gz" --out replay/out/day-2026-09-22 --json-chunk 500
