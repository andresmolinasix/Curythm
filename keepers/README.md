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
