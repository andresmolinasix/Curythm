# Gas profile: PriceOracle `update` and `read` (A3)

Owner: lane A. Contract: `src/PriceOracle.sol` (A1, merged in PR #13). Measured 2026-12-03 with Foundry/Anvil
**v1.10.1** (commit 7c15a1d), solc 0.8.39, `via_ir`, optimizer 200 runs, `evm_version = osaka`. Every number below is
also reported for **prague** (T20 fallback): the two hardforks give the same gas on these code paths (table §4).

Sources:
- **Regression guard:** `test/gas/PriceOracleGasProfile.t.sol` (`test_gas_update_<case>`, `test_gas_read_coldAndWarm`) and
  `test/gas/PriceOracleGas.t.sol` (A1: `test_gas_beforeSwap_oracleRead`, the 6k budget).
- **Real transaction gas:** receipts from `script/OracleGasProfile.s.sol` on Anvil (manual step; §6).
- **L1 data fee:** Base `GasPriceOracle` (`0x420…000F`), `getL1Fee`, at Base block 65,706,700 (§5).

## 1. Summary

| Item | Gas | Budget / note |
|---|---:|---|
| `read()` in-cap, cold (inside the hook's `staticcall`) | **5,386** | ≤ 6,000 (`GasBudget.ORACLE_READ_BUDGET`). **Recommendation for the owner:** `oracleGas` cap = 2 × 5,386 ≈ 10.8k. The 12k cap in ARCHITECTURE §12 stands until the owner decides; no code or parameter changes here |
| `read()` caller-side, cold (SafeCall + encode + cold account) | 8,769 | measured by `CallOutMeter` |
| `read()` from a contract, cold → warm in the same transaction | 8,657 → 2,161 | warm only when the same transaction touched the oracle earlier (update-then-swap bundle, multi-swap router) |
| `update()` 2-of-3 (G1 model), steady state, real receipt | **57,642** | 21k intrinsic + calldata + execution |
| `update()` first ever, 2-of-3 | 90,855 | zero → non-zero stores (+33k) |
| Each extra signature | ≈ +7,430 | ecrecover 3,000 + cold role slot 2,100 + 160 B calldata + loop |
| L1 data fee, 2-of-3 push (estimate) | 2.01e-8 ETH | ≈ 5% of the push cost at p50 |
| Cost per day, quorum 2, final push rule (signal + deviation 10 bps + heartbeat 300 s) | **$1.51 / $4.84** (high day, 2,419 pushes), **$0.45 / $1.45** (median day, 725 pushes) | p50 / p90 priority fee, G1 snapshot; L1 included, shown separately in §5 |

## 2. `update()` by push type (osaka, real receipts)

Anvil receipts, `gasUsed` = full transaction gas. Steady state = a previous update exists (non-zero → non-zero stores).
Each transaction starts cold (the oracle account is `tx.to`, so it's warm; its storage and the signers' role slots are
cold).

| Push type | What it writes | 1-of-1 | 2-of-3 | 3-of-5 |
|---|---|---:|---:|---:|
| first | zero → non-zero, both slots | 83,431 | 90,855 | 98,255 |
| signal (new lastMove, new price) | both slots | 50,131 | 57,555 | 64,991 |
| deviation (new price, lastMove carried) | both slots | 50,218 | 57,642 | 65,066 |
| heartbeat at an unchanged price | slot 0 only (sqrt slot rewritten with the same value) | 47,418 | 54,854 | 62,266 |
| recovery (30% crash at Δt = 570 s) | both slots | = deviation (in-test: 61,206 vs 61,218) | | |

Differences of ≤ 100 gas between signal and deviation come from calldata bytes (zero bytes in the signatures and
values), not from the logic.

## 3. `update()` by number of signatures N (deviation push)

Majority quorum (owner, 2026-12-03) makes 1-of-5 and 2-of-5 invalid, so each N runs on the smallest valid set.

| N (set) | Calldata | Unsigned tx (L1 input) | Receipt (osaka) | In-test (isolated tx) | Harness overhead | EIP-7623 floor |
|---|---:|---:|---:|---:|---:|---:|
| 1 (1-of-1) | 420 B | 468 B | 50,218 | 53,527 | 3,309 | 28,200 |
| 2 (2-of-3) | 580 B | 628 B | 57,642 | 61,219 | 3,577 | 31,810 |
| 3 (3-of-5) | 740 B | 788 B | 65,066 | 68,910 | 3,844 | 35,420 |
| 4 (quorum 3 of 5) | 900 B | 948 B | 72,490 | 76,603 | 4,113 | 39,030 |
| 5 (quorum 3 of 5) | 1,060 B | 1,108 B | 79,938 | 84,331 | 4,393 | 42,730 |

- The EIP-7623 calldata floor (`21,000 + 10 × tokens`, tokens = zero bytes + 4 × non-zero bytes) never binds: execution
  dominates. `test_gas_update_n*` asserts it.
- **In-test numbers vs receipts (correction to the A1 report).** `forge` runs with `isolate = true` (see `forge config`),
  so the `gasleft` difference around `oracle.update` in a test is a whole isolated transaction: 21k intrinsic +
  calldata + execution, not execution alone as the A1 report first said. The in-test numbers are 3.3–4.4k above the real
  receipts (harness overhead: the test contract's own call, ABI re-encoding of the arguments in memory). They stay the
  regression guard (each `test_gas_update_*` asserts ≤ its A3 baseline + 10%). The receipts are the numbers to use for
  costs.
- G1's model contract measured 52,762 / 60,409 / 68,067 for quorum 1 / 2 / 3. The real oracle is 4–5% cheaper per
  push, so G1's cost table is slightly conservative.

## 4. osaka vs prague

Same script and tests with `FOUNDRY_EVM_VERSION=prague` (no `foundry.toml` change), against `anvil --hardfork prague`.

| Case | osaka | prague |
|---|---:|---:|
| `read()` in-cap, cold | 5,386 | 5,386 |
| `read()` cold → warm (same tx) | 8,657 → 2,161 | 8,657 → 2,161 |
| `update()` first, 2-of-3 (receipt) | 90,855 | 90,855 |
| `update()` first, 1-of-1 / 3-of-5 (receipt) | 83,431 / 98,255 | 83,419 / 98,255 |
| `update()` signal, 1-of-1 / 2-of-3 / 3-of-5 (receipt) | 50,131 / 57,555 / 64,991 | 50,131 / 57,543 / 64,991 |
| `update()` deviation, 1-of-1 / 2-of-3 / 3-of-5 (receipt) | 50,218 / 57,642 / 65,066 | 50,206 / 57,642 / 65,078 |
| `update()` heartbeat, 1-of-1 / 2-of-3 / 3-of-5 (receipt) | 47,418 / 54,854 / 62,266 | 47,430 / 54,842 / 62,290 |
| `update()` 4 / 5 signatures (receipt) | 72,490 / 79,938 | 72,502 / 79,962 |
| in-test (`test_gas_update_*`) | identical | identical |

Differences of ≤ 24 gas in a few receipts come from the signature bytes (each run signs different timestamps, so the
number of zero bytes in r/s varies), not from the hardfork. Osaka's changes (MODEXP repricing, the per-transaction
gas cap, CLZ) don't touch these paths: no MODEXP, transactions far below 2^24 gas.

## 5. Cost on Base (estimate)

**L2 execution** = receipt gas × (base fee + priority fee). **L1 data fee** is separate (OP Stack, Fjord formula, as
implemented by `GasPriceOracle.getL1Fee`):

```
fastlzSize    = len(FastLZ(unsigned RLP tx)) + 68            # 68 = signature allowance
estimatedSize = max(100 × 1e6, −42,585,600 + 836,500 × fastlzSize)
l1Fee         = estimatedSize × (16 × baseFeeScalar × l1BaseFee + blobBaseFeeScalar × blobBaseFee) / 1e12
```

**Snapshots** (both 2026-12-03):
- L2 prices and ETH/USD: G1's snapshot (`keepers/README.md` on lane G, "Push rule: cost on the fixture days"): Base
  mainnet over 1,024 blocks to block 65,640,449 (17:21 UTC); base fee median 0.0050 gwei; priority fee median-of-p50
  0.0012 gwei, median-of-p90 0.0156 gwei; ETH/USD $1,662.01. Reused so the tables compare with G1's.
- L1 parameters: Base block **65,706,700** (21:01:55 UTC), `GasPriceOracle` v1.6.0 (Fjord and Isthmus active):
  `l1BaseFee` = 740,567,405 wei, `blobBaseFee` = 43,902,794 wei, `baseFeeScalar` = 2,269,
  `blobBaseFeeScalar` = 1,055,762. Read with `cast call` against `https://mainnet.base.org`.
- `getL1Fee` was called with the **unsigned** EIP-1559 RLP of each push (chain 8453, the update calldata from
  `test_gas_update_n*`), as the predeploy expects. It does not include an Isthmus operator fee.

**Per push** (deviation; L2 at p50 / p90; L1 estimate kept separate):

| N | L2 gas (receipt) | L2 cost p50 / p90 (ETH) | L1 data fee (ETH, estimate) | L1 gas used (est.) | Total per push p50 / p90 (USD) | L1 share at p50 |
|---|---:|---:|---:|---:|---:|---:|
| 1 | 50,218 | 3.11e-7 / 1.03e-6 | 1.44e-8 | 2,932 | $0.00054 / $0.00174 | 4.4% |
| 2 | 57,642 | 3.57e-7 / 1.19e-6 | 2.01e-8 | 4,083 | $0.00063 / $0.00201 | 5.3% |
| 3 | 65,066 | 4.03e-7 / 1.34e-6 | 2.49e-8 | 5,060 | $0.00071 / $0.00227 | 5.8% |
| 4 | 72,490 | 4.49e-7 / 1.49e-6 | 2.99e-8 | 6,077 | $0.00080 / $0.00253 | 6.2% |
| 5 | 79,938 | 4.96e-7 / 1.65e-6 | 3.50e-8 | 7,108 | $0.00088 / $0.00279 | 6.6% |

**Per day**, the owner's final push rule: signal + deviation 10 bps + heartbeat 300 s. G1's final counts (lane G commit
87dffd5, `keepers/README.md`, "Push rule: final"):

| Day | Pushes | Signal | Deviation | Heartbeat | First |
|---|---:|---:|---:|---:|---:|
| 2026-11-21 (high vol) | 2,419 | 1,551 | 797 | 70 | 1 |
| 2026-09-22 (median vol) | 725 | 174 | 460 | 90 | 1 |

Gas per day = Σ count × the receipt gas of that push type for the quorum's set (§2: signal / deviation / heartbeat /
first = 50,131 / 50,218 / 47,418 / 83,431 at 1-of-1; 57,555 / 57,642 / 54,854 / 90,855 at 2-of-3; 64,991 / 65,066 /
62,266 / 98,255 at 3-of-5). The L1 data fee is per push (§5 per-N estimate × pushes), kept separate:

| Quorum | Day | Gas / day | L2 USD / day (p50 / p90) | L1 data fee / day (estimate) | Total USD / day (p50 / p90) |
|---|---|---:|---:|---:|---:|
| 1 | high | 121.2M | $1.25 / $4.15 | 3.49e-5 ETH ($0.06) | $1.31 / $4.21 |
| 1 | median | 36.2M | $0.37 / $1.24 | 1.05e-5 ETH ($0.02) | $0.39 / $1.26 |
| 2 | high | 139.1M | $1.43 / $4.76 | 4.86e-5 ETH ($0.08) | **$1.51 / $4.84** |
| 2 | median | 41.6M | $0.43 / $1.42 | 1.46e-5 ETH ($0.02) | **$0.45 / $1.45** |
| 3 | high | 157.1M | $1.62 / $5.38 | 6.02e-5 ETH ($0.10) | $1.72 / $5.48 |
| 3 | median | 46.9M | $0.48 / $1.61 | 1.81e-5 ETH ($0.03) | $0.51 / $1.64 |

- The heartbeat receipt is the unchanged-price case (only slot 0 is rewritten). A heartbeat whose price moved by
  < 10 bps writes both slots and costs as a deviation push. Counting every heartbeat that way adds at most 0.25M gas
  per day (≤ 0.6%), below the precision of these tables.
- G1's provisional figures for the same rule, with its model's 60,409 gas and its L1 figure of 4.71e-8 ETH per push
  (block 65,640,449), are $1.70 / $5.20 (high) and $0.51 / $1.56 (median). The real oracle is 11–12% cheaper: 4–5%
  from execution gas and the rest from the lower L1 estimate.
- The L1 fee moves with Ethereum fees and with the input. G1's figure is 2.3× this estimate, partly because the L1 base
  fee moved between the two snapshots (about 3.7 h apart) and partly because G1 passed a signed transaction: a signed
  2-of-3 push gives 2.44e-8 ETH at block 65,706,700, against 2.01e-8 unsigned. Either way it stays a small share
  (≈ 5–11%) of the cost.

## 6. Reproduce

Tests (regression guard, no node needed):

```
forge test --match-path "test/gas/PriceOracleGas*.t.sol" -vv
FOUNDRY_EVM_VERSION=prague forge test --match-path "test/gas/PriceOracleGas*.t.sol" -vv
```

Receipts (manual; Anvil account #0 is a public test key):

```
anvil --hardfork osaka                      # or: --hardfork prague, and prefix forge with FOUNDRY_EVM_VERSION=prague
cast rpc evm_mine --rpc-url http://127.0.0.1:8545   # fresh block time: updates must be ≤ 60 s old (maxUpdateAge)
forge script script/OracleGasProfile.s.sol --rpc-url http://127.0.0.1:8545 --broadcast \
  --private-key 0xac0974bec39a17e36ba4a6b4d238ff944bacb478cbed5efcae784d7bf4f2ff80
python -c "import json; d=json.load(open('broadcast/OracleGasProfile.s.sol/31337/run-latest.json')); print([int(r['gasUsed'],16) for r in d['receipts']])"
```

Receipt order: for each of 1-of-1, 2-of-3, 3-of-5: deploy, first, signal, deviation, heartbeat; then on 3-of-5,
deviation with 4 and 5 signatures. Without the `evm_mine` step, a node that has been idle for more than about 20 s
gives a stale `block.timestamp` to the simulation and the broadcast updates fail with `UpdateTooOld`.

L1 data fee: take the `calldata` logged by `test_gas_update_n*` (`-vv`), build the unsigned type-2 RLP
(`[8453, nonce, maxPriorityFee, maxFee, gasLimit, oracle, 0, calldata, []]`, prefixed with `0x02`), then
`cast call 0x420000000000000000000000000000000000000F "getL1Fee(bytes)(uint256)" <rlp> --rpc-url https://mainnet.base.org --block <n>`.
The nonce and fee fields change the size by a few bytes only.
