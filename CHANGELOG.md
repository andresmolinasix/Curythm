# Changelog

## Unreleased

### T0.1 Scaffold
- Foundry v1.10.1, Soldeer-only dependencies (no submodules), pinned: forge-std 1.17.0, OpenZeppelin Contracts 5.7.0, OpenZeppelin uniswap-hooks v1.2.1, v4-core `59d3ecf`, v4-periphery `3231810`, solmate `4b47a19`, permit2 `cc56ad0`. One v4-core in the tree.
- `foundry.toml`: solc 0.8.39 for our code (auto-detect for dependencies), `evm_version = osaka`, via_ir and optimizer, upstream settings for v4-core sources, fuzz/invariant settings, `ci` and `replay` profiles.
- Hand-maintained `remappings.txt` with package-style prefixes.
- CI: Soldeer install, fmt check, build with sizes, tests, coverage gate (≥ 90% on `src/`), Slither.
- Smoke test: PoolManager deployed from its artifact into a 0.8.39 test; BaseHook-derived hook with the v1 flags at a mined address; ETH/USDC dynamic-fee pool (tickSpacing 60) initialized.
- Removed `forge init` leftovers (`.gitmodules`, `foundry.lock`); renamed the design docs to `ARCHITECTURE.md` / `BACKLOG.md`; removed a leftover chat line from `curythm.md`.
