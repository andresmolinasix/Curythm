# Replay fixture (H1): Base 0.30 %, 2026-11-21 06:00:01–07:00:01 UTC

The CI hour of G1 (`test/fixtures/g1/`, the hour of the high-volatility day with the most > 5 bps moves). 2026-11-21 is a
**Saturday**: H4 never draws elasticity conclusions from it alone.

| File | What |
|---|---|
| `ci_hour_swaps.parquet` | The 176 base_030 swaps with `timestamp` in [06:00:01, 07:00:01), copied row for row (original columns `block`, `log_index`, `tx_hash`, `timestamp`, `sender`, `amount0`, `amount1`, `sqrt_price_x96`, `liquidity`, `tick`, `fee`) from `swaps_eth_usdc_030_base_v4.parquet`. |
| `events-2026-11-21.jsonl.gz` | 604 ordered events: 428 oracle updates (G1's pushes for the hour: first 1, signal 354, deviation 73) and 176 swaps. Latency 1 s, tie rule auto (= swaps-first). |
| `manifest-2026-11-21_2026-11-21.json` | Sources with sha256, settings, block-time segment (0.2 s), counts, outputs. |
| `state-after-2026-11-21.json` | The checkpoint the exporter writes after the window. |

Event format, placement and tie rule: `replay/exporter/events.py`. Plain-JSON chunks for `vm.parseJson` (format in
`replay/exporter/writer.py`) are not committed (about 181 KB for this hour); regenerate them with `--json-chunk N`.

Regenerate (from the repo root, byte-identical; `replay/tests/test_fixture.py` checks it):

```
python -m replay.exporter fixture --pool base_030 --swaps test/fixtures/replay/ci_hour_swaps.parquet \
  --out test/fixtures/replay --bars test/fixtures/g1/ci_hour_bars.csv.gz --day 2026-11-21 \
  --start-ts 1795240801 --end-ts 1795244401 --latency 1 --no-trace
```
