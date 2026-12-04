# Replay fixtures (H1, H2): Base 0.30 %, the CI hour 2026-11-21 06:00:01–07:00:01 UTC and the day 2026-09-22

The CI hour of G1 (`test/fixtures/g1/`, the hour of the high-volatility day with the most > 5 bps moves). 2026-11-21 is a
**Saturday**: H4 never draws elasticity conclusions from it alone.

| File | What |
|---|---|
| `ci_hour_swaps.parquet` | The 176 base_030 swaps with `timestamp` in [06:00:01, 07:00:01), copied row for row (original columns `block`, `log_index`, `tx_hash`, `timestamp`, `sender`, `amount0`, `amount1`, `sqrt_price_x96`, `liquidity`, `tick`, `fee`) from `swaps_eth_usdc_030_base_v4.parquet`. |
| `events-2026-11-21.jsonl.gz` | 604 ordered events: 428 oracle updates (G1's pushes for the hour: first 1, signal 354, deviation 73) and 176 swaps. Latency 1 s, tie rule auto (= swaps-first). |
| `manifest-2026-11-21_2026-11-21.json` | Sources with sha256, settings, block-time segment (0.2 s), counts, outputs. |
| `state-after-2026-11-21.json` | The checkpoint the exporter writes after the window. |
| `events-2026-09-22.jsonl.gz` | (H2) The full day 2026-09-22 (Tuesday, calm): 1,690 events, 725 oracle updates and 965 swaps, latency 1 s, tie rule auto, gaps 0. Exported with `python -m replay.exporter days --from 2026-09-22 --to 2026-09-22` from the full swap file and the Binance 1 s data (neither is in the repo); sha256 `e971c511f449ca5f28e09542c818e68dc21399277f64bed6c5ac6a76bdbdff18`, re-exported byte-identically on 2026-12-03. |
| `manifest-2026-09-22.json` | (H2) Its manifest, with source paths reduced to file names (sizes and sha256 kept) and the machine-specific `run` blocks removed. |

The CI hour has flagged swaps in both directions (83 ETH buys after up-moves, 33 ETH sells after down-moves at latency 1 s);
`replay/forge/ReplayRuns.t.sol` fails if either direction is missing.

Event format, placement and tie rule: `replay/exporter/events.py`. Plain-JSON chunks for `vm.parseJson` (format in
`replay/exporter/writer.py`) are not committed (about 181 KB for this hour); `bash replay/ci_replay.sh [latency]` regenerates them into
`replay/out/` (the CI hour at latency 0, 1 or 2 from the bars and swaps; the day with `python -m replay.exporter chunk`).

Regenerate (from the repo root, byte-identical; `replay/tests/test_fixture.py` checks it):

```
python -m replay.exporter fixture --pool base_030 --swaps test/fixtures/replay/ci_hour_swaps.parquet \
  --out test/fixtures/replay --bars test/fixtures/g1/ci_hour_bars.csv.gz --day 2026-11-21 \
  --start-ts 1795240801 --end-ts 1795244401 --latency 1 --no-trace
```
