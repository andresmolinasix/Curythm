# G1 fixtures — oracle updater

Source: Binance spot 1 s klines (ETHUSDT, USDCUSDT), read only from `tempLab/binance_spot/1s/`. The reference is
research `curated/c1_reference.py` (proposal 001), run **unmodified** on day slices. It reads the research's own
two-year files; outputs went to a scratch folder.

## Fixture days (selection rule, recorded 2026-12-03)

- **Window:** the 90 most recent complete UTC days in the 90-day Binance files, 2026-09-03 … 2026-12-01. The 1 s grid
  has no gaps.
- **Volatility of a day:** √Σ r², where r is the 1-minute log return of `pref`, taken at minute ends
  (`ts % 60 == 0`) that fall in that day (`ts − 1`).
- **High day:** the most volatile day. **Median day:** the lower median, i.e. the 45th of the 90 days sorted by
  volatility ascending.
- Tool: `python -m keepers.oracle_updater.fixtures select`.

| Role | Day | Daily vol (1-min, not annualised) | σ_r annualised | > 5 bps moves |
|---|---|---:|---:|---:|
| High | **2026-11-21** | 5.42 % | 103.6 % | 1,551 |
| Median | **2026-09-22** | 2.58 % | 49.4 % | 174 |

## Validation against research

1. **Full days, against c1** (`fixtures verify`). The streaming updater reads the raw daily zips; c1 reads the two-year
   file. Both days match on all 86,400 s: `ts`, ETHUSDT, the smoothed U and `pref` are bit-identical (max relative
   difference 0.0), and `last_move_ts` and `last_move_sign` are equal. The exact 1e18 integer price is within 4.4e-16
   of c1's float `pref`.
2. **A figure the research reported.** No research report gives a per-day value for these two days; the per-day panel
   `daily_summary.csv` is not on disk. The closest is the monthly σ_r in `curated/02_markouts.md` §2: the median over
   days of √(mean r1m² × 525,600). Recomputed from this reference:

   | Month | This reference | Reported in research |
   |---|---:|---:|
   | 2026-09 | 46.64 % | 47 % |
   | 2026-10 | 45.88 % | 46 % |
   | 2026-11 | 65.33 % | 65 % |

## Files

| File | What | Regenerate |
|---|---|---|
| `ci_hour_bars.csv.gz` | Aligned closes, 2026-11-21 05:00–07:00 UTC (7,200 s). The first hour only warms up the reference. | `fixtures ci-hour` |
| `ci_hour_c1.csv` | c1 output for 06:00–07:00, the hour of the high day with the most moves (354): `ts, eth, u, pref, last_move_ts, last_move_sign` | `fixtures ci-hour` |
| `signed_updates.json` | First 24 pushes of that hour under the push rule (heartbeat 300 s), signed 2-of-3 with public test keys for chainId 31337 and oracle `0x…0C1A11`. Used by `test/keepers/OracleTypedData.t.sol`. | `fixtures vectors --start-ts 1795240801 --n 24` |

The keys in `keepers/oracle_updater/fixtures.py` (`VECTOR_KEYS`) are public test keys. Never use them on a real chain.
