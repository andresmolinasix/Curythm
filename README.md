# Curated Liquidity Hook

A Uniswap v4 hook and vault for an ETH/USDC 0.30% dynamic-fee pool. The hook prices each swap from a fast CEX price signal, adding a directional surcharge to flow that trades with a recent move. A single ERC-4626 vault (USDC) owns all of the pool's liquidity and runs it market-neutral with a perp hedge.

- Design: [ARCHITECTURE.md](ARCHITECTURE.md)
- Build plan: [BACKLOG.md](BACKLOG.md)
- Research inputs: `research/` (local only, git-ignored): `research_README.md` with the §12 test vectors, `curated_route_v1.md`, `lp_math.py`
- Committed test data: `test/fixtures/vectors.json` (README §12 vectors with reference values) and `test/reference/lp_math.py` + `gen_vectors.py` (`python test/reference/gen_vectors.py` regenerates the fixture)
- Interfaces frozen at tag `v1-frozen`: `src/interfaces/`, `src/libraries/SafeCall.sol`; rule map, sequences and threat model in `design/`

Status: **interfaces frozen (`v1-frozen`).** Production contracts are being built in lanes (BACKLOG §3).

## Integrators: gas limit for swaps in this pool

The hook never lets a broken dependency revert a swap (fail-open), **but it does revert a swap sent with too little gas.** Before each call-out (oracle and trigger in `beforeSwap`, RiskEngine in `afterSwap`) the hook checks it can forward the full gas cap. If not, it reverts with `SafeCall__InsufficientGas(uint256 gasLeft, uint256 required)` (selector `0x71a3e284`). This stops a swapper from starving the oracle or trigger call so that it fails open and skips the surcharge (threat T22, `design/threat_model.md`).

**Minimum margin** on top of the gas a normal swap in a plain v4 pool uses:

```
margin = ((oracleGas + triggerGas + riskGas) × 64/63 + 3 × 5,000) × (64/63)^d
```

- The caps are read from `hook.config()` (`HookConfig.oracleGas`, `triggerGas`, `riskGas`). They are governance parameters, so recompute after a `ConfigSet` event.
- `× 64/63 + 5,000` per call is what `SafeCall.requiredGas(cap)` checks at the hook (`SafeCall.CALL_OVERHEAD` = 5,000).
- `(64/63)^d` covers EIP-150 retention on the way down to the hook. With the v4 unlock pattern, d = 4 (router → `PoolManager.unlock` → `router.unlockCallback` → `PoolManager.swap` → hook). Add 1 for each extra frame your router adds, such as a multicall wrapper.
- This is conservative: it assumes every callee burns its whole cap. Normal calls use far less.

**Target: margin ≤ 120,000 gas** (ARCHITECTURE §12), with caps set to about 2× the measured cost of each call-out. With the budget caps (12,000 / 8,000 / 76,000) the margin is **≈ 119,800 gas**. Final caps are set in D5 and this figure is updated then. The gas the call-outs actually spend on a normal swap is targeted at ≤ 60,000.

- `eth_estimateGas` already finds a limit that passes the check (the check reverts below it), so estimated swaps work. Keep your usual buffer, because state (cold vs warm slots) can change between estimation and inclusion.
- Hard-coded gas limits (aggregator gas tables, solver quotes) must include the margin above.
- `SafeCall__InsufficientGas` means "raise the gas limit". It is not a hook or oracle failure, and resending with more gas succeeds.

## Setup

### Prerequisites

| Tool | Version | Notes |
|---|---|---|
| Foundry | **v1.10.1** | Install with `foundryup --install v1.10.1`. A plain `foundryup` installs the upstream `stable` tag, which still points at 1.5.1, and 1.5.1 cannot resolve solc 0.8.39. |
| Python | ≥ 3.11 | Only for Slither and, later, the replay pipeline and the `ffi` differential tests |

### Install and test

```shell
forge soldeer install   # fetches the dependencies pinned in foundry.toml / soldeer.lock into dependencies/
forge build
forge test
```

There are no git submodules. `dependencies/` is git-ignored and rebuilt from `soldeer.lock`.

### Toolchain choices (verified 2026-12-03)

| Item | Choice | How it was checked |
|---|---|---|
| Solidity (our code) | **0.8.39**, exact pragma | `latestRelease` in binaries.soliditylang.org `list.json` (a 0.9.0 build is listed but is not the latest release) |
| Solidity (dependencies) | Their own pins via `auto_detect_solc` | v4-core `PoolManager` is `=0.8.26` |
| EVM version | **osaka** | Base: Azul upgrade (2026-05-28) brought the Osaka EVM changes, including CLZ (EIP-7939). Unichain: OP Stack Upgrade 19 "Karst" brings Osaka and is listed as active. Re-check Unichain before deploying there. Anvil: `anvil --hardfork osaka`. |
| via_ir / optimizer | on / 200 runs | v4-core sources use Uniswap's own settings (0.8.26, cancun, 44,444,444 runs) through `compilation_restrictions`, so PoolManager matches upstream (23,996 bytes) |

### Dependencies (Soldeer)

| Package | Pin | Why this pin |
|---|---|---|
| forge-std | 1.17.0 (registry) | Latest release |
| OpenZeppelin Contracts | 5.7.0 (registry) | Latest release; ERC4626, AccessControl, TimelockController, Pausable, ReentrancyGuardTransient, EIP712/ECDSA |
| OpenZeppelin uniswap-hooks | v1.2.1 (`acbd604`) | Latest non-RC release (v1.3.0 is rc.0 only) |
| Uniswap v4-core | `59d3ecf` | The commit v4-periphery `3231810` pins. uniswap-hooks v1.2.1 pins `d153b04`, which is 7 commits later with no changes under `src/`, so it is compatible |
| Uniswap v4-periphery | `3231810` | No tags upstream; pinned commit |
| solmate | `4b47a19` | The commit v4-core `59d3ecf` pins |
| permit2 | `cc56ad0` | The commit v4-periphery `3231810` pins |

The tree holds exactly one copy of v4-core and one of OpenZeppelin Contracts. Soldeer runs with `recursive_deps = false` and every transitive dependency is pinned at the top level. `remappings.txt` is maintained by hand (`remappings_generate = false`) because the dependencies import through package prefixes such as `@uniswap/v4-core/` and `@openzeppelin/contracts/`.

### Pragma policy

- Production contracts (`src/`): `pragma solidity 0.8.39;`.
- Tests and scripts: also `0.8.39`. They deploy `PoolManager` from its compiled artifact with `deployCode("PoolManager.sol:PoolManager", abi.encode(owner))`, because a 0.8.39 file cannot import the `=0.8.26` source. [test/utils/Artifacts.sol](test/utils/Artifacts.sol) is the only `0.8.26` file. It holds no logic and exists only so the artifact gets built.
- Libraries and interfaces from v4-core, periphery, OZ, permit2 and solmate (`^0.8.0` up to `^0.8.26`) import directly into 0.8.39 code.

### Profiles

| Profile | Use |
|---|---|
| `default` | Local development: fuzz 1,000 runs, invariant 256×100 |
| `ci` | CI (`FOUNDRY_PROFILE=ci`): fuzz 10,000 runs, invariant 512×200 |
| `diff` | Differential tests in `diff/` (`ffi`), fuzz 512 runs, fixed seed (`FOUNDRY_PROFILE=diff forge test`; on Windows also `PYTHON=python`) |
| `coverage` | Coverage only: drops the v4-core compilation restrictions so hits map to the right files |
| `replay` | Historical replay (Lane H): `ffi`, reads `replay/fixtures/`, writes `replay/out/`, runs `test/replay/**` only |

### CI

`.github/workflows/test.yml` (every push and PR). The first five are the required checks on `main`:
- **Build, format, test:** `forge soldeer install`, `forge fmt --check`, `forge build --sizes`, `forge test` (profile `ci`).
- **Differential:** `FOUNDRY_PROFILE=diff forge test` (ffi against `test/reference/*.py`) and `forge fmt --check diff`. Fixed fuzz seed, so the result is deterministic per commit.
- **Coverage:** `FOUNDRY_PROFILE=coverage forge coverage --ir-minimum`, then the ≥ 90% line gate on `src/` (`.github/scripts/coverage_gate.py`).
- **Slither:** `--fail-high`.
- **Gas snapshot:** exact `--check` on `main`; elsewhere a diff that flags hook-callback tests more than 5% more expensive.
- **forge lint:** report-only (never fails the build). It replaces Aderyn, which is retired upstream.

`.github/workflows/nightly.yml` (daily, and on demand with an optional seed; not required): the `ci` suite and the differential suite with a random seed and more runs. The seed is printed in the job summary. Failing cases persist in `cache/fuzz` and `cache/invariant` (kept between nights by `actions/cache`) and are replayed first. Each failure found becomes a named regression test.

## Layout

```
src/                 interfaces/ (frozen, v1-frozen), libraries/ (SafeCall)
test/                Smoke.t.sol, unit/, mocks/, utils/ (HookMiner, Artifacts); fuzz/ invariant/ integration/ replay/ from T0.3
test/fixtures/       committed test data (vectors.json; route_v1_targets.json for I3)
test/reference/      Python references (lp_math.py, gen_vectors.py)
design/              interface_map.md, sequences.md, threat_model.md
script/              deployment scripts
research/            research inputs (local only, git-ignored)
```

## Commands

```shell
forge fmt                                   # format
FOUNDRY_PROFILE=coverage forge coverage --ir-minimum --no-match-test "^test_gas"   # coverage profile; gas tests excluded
FOUNDRY_PROFILE=ci forge test               # CI-depth fuzzing
FOUNDRY_PROFILE=diff forge test             # differential fuzz in diff/ vs test/reference/*.py via ffi (PYTHON=python3 by default)
anvil --hardfork osaka                      # local chain matching evm_version
python -m slither . --filter-paths "dependencies|test|script"
```
