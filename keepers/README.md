# Keepers (Lane G) — G1 oracle updater

Python 3.11; dependencies in `requirements.txt`. Run everything from the repo root (`keepers` is a package).

```
python -m pytest keepers/tests                        # unit, Hypothesis, CI-hour acceptance, Anvil (skips without anvil/out/)
python -m keepers.oracle_updater replay --help        # replay Binance files; sign; write JSONL and/or submit
python -m keepers.oracle_updater.fixtures --help      # select / slice / verify / ci-hour / vectors
python -m keepers.oracle_updater.cost --help          # pushes/day, gas per push, cost/day on Base
```

## Modules (`keepers/oracle_updater/`)

| Module | Role |
|---|---|
| `reference.py` | **The one definition** of the reference price and lastMove (proposal 001, research `c1_reference.py`), plus the on-chain encoding. `ReferenceState` streams; `reference_frame` is vectorised. H1 imports this module. |
| `source.py` | `BarSource` interface (where the live websocket source plugs in, I2); Binance file sources (consolidated csv.gz, raw daily zips with ms/µs times; read-only); the compact fixture format. |
| `typed_data.py` | EIP-712 domain and types (proposal `design/changes/G1-oracle-typed-data.md`); `PriceUpdate` with range checks; `SignerSet` (N keys, signatures sorted by signer). |
| `policy.py` | When to push: a new > 5 bps move (signal), a heartbeat (default 300 s), and optionally every second while a move is within `keep_fresh_s`. |
| `replay.py` | The loop: bars → reference → policy → sign → JSONL (H1 hand-off) and/or submitter. |
| `submitter.py` | web3 relay: signs `oracle.hashUpdate(u)` and fails if it differs from the local digest; on Anvil, `warp` sets each block to the data timestamp. |
| `anvil.py` | Local Anvil (Osaka) and deployment of the test-only model `test/keepers/OracleTypedDataModel.sol`. |
| `fixtures.py` | Fixture-day selection rule, slicing, `verify` against c1, the CI hour, and Forge vectors (`test/fixtures/g1/README.md`). |
| `cost.py` | Push-rule cost report. |

Keys are read from the environment, never from arguments: `ORACLE_SIGNER_KEYS` (comma-separated) and
`ORACLE_RELAYER_KEY`.

## Out of scope for G1 (goes to I2)

- **Live Binance websocket source.** It implements `BarSource`. Each `Bar` must be emitted when its second closes, with
  both symbols aligned.
- **Running against A1's oracle.** The tests use the model; point `test_anvil.py` and `OracleTypedData.t.sol` at A1
  once it lands.
- **Several relayers / priority-fee strategy** (threat T3).

## Push rule: final (owner decisions 2026-12-03)

Signal + deviation 10 bps + heartbeat 300 s. Tool: `python -m keepers.oracle_updater.cost day --raw-dir … --day …`.
It runs one process per day, streams only that day plus a 1 h warm-up, and uses no Anvil and no network. Cost uses the
quorum-2 gas (60,409) and the Base snapshot measured below; both are provisional until A1/A3.

| | 2026-09-22 (median vol) | 2026-11-21 (high vol) |
|---|---:|---:|
| Pushes/day | 725 | 2,419 |
| … signal / deviation / heartbeat / first | 174 / 460 / 90 / 1 | 1,551 / 797 / 70 / 1 |
| Largest \|Δprice\| between consecutive pushes | 25.66 bps | 45.63 bps |
| Largest 1 s / 10 s move | 20.40 / 23.63 bps | 45.77 / 135.36 bps |
| A1 bound (150 bps + 5 bps/s since last accepted): rejected updates | 0 (max 0.105 of bound) | 0 (max 0.285 of bound) |
| Cost/day, p50 / p90 priority | $0.51 / $1.56 | $1.70 / $5.20 |
| Peak working set of the run | 61.6 MB | 61.6 MB |

Submission latency and A1's 60 s max-age check are measured in I2. The updater signs an update in the same second as
the observation, well within that 60 s.

## Push rule: first measurement (before the deviation push)

Tool: `python -m keepers.oracle_updater.cost`, run 2026-12-03. Methods and caveats:
- **Gas** comes from Anvil (Osaka) receipts for every push of 2026-11-21, replayed into the **test-only model** of the
  proposal (2-slot packed state, EIP-712, sorted ECDSA). It includes the 21k intrinsic cost and calldata. A1/A3
  measure the real oracle.
- **Base prices:** a snapshot of mainnet over 1,024 blocks to block 65,640,449 (17:21 UTC). Base fee median
  0.0050 gwei; priority fee median-of-p50 0.0012 gwei, median-of-p90 0.0156 gwei. L1 data fee per push 4.71e-8 ETH,
  from `GasPriceOracle.getL1Fee` on a real signed push.
- **ETH/USD:** $1,662.01, the reference price at the end of 2026-12-01.

**Pushes per day.** "fresh 12" = pushing every second while a move is younger than W = 12 s (design note §3, option a).

| Day | Moves > 5 bps | signal + hb 300 s | signal + hb 600 s | signal + fresh 12 + hb 300 s | every second (ARCH §6) |
|---|---:|---:|---:|---:|---:|
| 2026-11-21 (high) | 1,551 | 1,715 | 1,613 | 9,599 | 86,400 |
| 2026-09-22 (median) | 174 | 397 | 262 | 2,239 | 86,400 |

Largest |Δprice| between consecutive pushes: 61.8 bps (high day) and 53.8 bps (median day), with heartbeat 300 or 600 s.
So `maxChangeBps` must be well above 62 bps, or honest heartbeats get rejected; ≥ 150 bps leaves room for calmer
days.

**Gas per push** (steady state; the first push costs about 32k more because it writes zero → non-zero slots):

| Quorum | Gas (median) | Calldata | Signed tx |
|---:|---:|---:|---:|
| 1 | 52,762 | 420 B | 535 B |
| 2 | 60,409 | 580 B | 695 B |
| 3 | 68,067 | 740 B | 855 B |

**Cost per day on Base, quorum 2** (USD; p50 / p90 priority fee):

| Day | signal + hb 300 s | signal + hb 600 s | signal + fresh 12 + hb 300 s | every second |
|---|---:|---:|---:|---:|
| 2026-11-21 (high) | $1.20 / $3.69 | $1.13 / $3.47 | $6.73 / $20.63 | $60.57 / $185.70 |
| 2026-09-22 (median) | $0.28 / $0.85 | $0.18 / $0.56 | $1.57 / $4.81 | $60.57 / $185.70 |

Per push: $0.00070 (p50) / $0.00215 (p90). The L1 data fee is about 11% of a push at p50. Quorum 1: about 12%
cheaper; quorum 3: about 12% dearer.
