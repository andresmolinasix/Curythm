# Changelog

## Unreleased

### T0.2 Interfaces + mocks (pending review; not yet tagged `v1-frozen`)
- `src/interfaces/`: ICuratedHook, IToxicityTrigger, IPriceOracle, IRiskEngine, IStrategyManager, ICuratedVault (ERC-4626 + FIFO queue), IHedgeReporter, IGuardian, plus ISwapAdapter, ILendingAdapter (off in v1), ICuratedEvents, Roles and CuratedTypes (structs, units, codes).
- Fail-open wire format: oracle `read()` returns 160 bytes, trigger `multiplier()` returns 32 bytes and RiskEngine `recordSwap()` returns 192 bytes, all full-width types so any payload of the right length decodes without reverting; returnbomb note.
- `test/mocks/`: a mock per interface; `FailureModes` (revert, empty/short/long return, gas burn) for oracle, trigger and RiskEngine; a working ERC-4626 + queue vault mock.
- `test/unit/Interfaces.t.sol`: wire-length and decode fuzz tests, fail-open behaviour of every mock mode under a gas cap, vault buffer/queue flow, kill-state direction rules.
- `design/interface_map.md`, `design/sequences.md`, `design/threat_model.md`.

### T0.1 follow-ups
- HookMiner unit tests (`test/unit/HookMiner.t.sol`): mined addresses carry exactly the six v1 flags and none of the other eight (fuzzed over deployer and constructor args); BaseHook rejects addresses with an extra, missing or return-delta flag; miner edge cases.
- `NoOpV1Hook` and `V1_FLAGS` moved to `test/mocks/NoOpV1Hook.sol` (shared by the smoke and miner tests).
- CI: `forge lint` job, report-only (Aderyn is retired upstream).
- Remappings: added `v4-core/` and `v4-periphery/` import styles (BACKLOG v1.3).
- ARCHITECTURE.md and BACKLOG.md updated to v1.3; `research/` is local-only (git-ignored).

### T0.1 Scaffold
- Foundry v1.10.1, Soldeer-only dependencies (no submodules), pinned: forge-std 1.17.0, OpenZeppelin Contracts 5.7.0, OpenZeppelin uniswap-hooks v1.2.1, v4-core `59d3ecf`, v4-periphery `3231810`, solmate `4b47a19`, permit2 `cc56ad0`. One v4-core in the tree.
- `foundry.toml`: solc 0.8.39 for our code (auto-detect for dependencies), `evm_version = osaka`, via_ir and optimizer, upstream settings for v4-core sources, fuzz/invariant settings, `ci` and `replay` profiles.
- Hand-maintained `remappings.txt` with package-style prefixes.
- CI: Soldeer install, fmt check, build with sizes, tests, coverage gate (≥ 90% on `src/`), Slither.
- Smoke test: PoolManager deployed from its artifact into a 0.8.39 test; BaseHook-derived hook with the v1 flags at a mined address; ETH/USDC dynamic-fee pool (tickSpacing 60) initialized.
- Removed `forge init` leftovers (`.gitmodules`, `foundry.lock`); renamed the design docs to `ARCHITECTURE.md` / `BACKLOG.md`; removed a leftover chat line from `curythm.md`.
