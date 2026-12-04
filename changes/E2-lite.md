# E2-lite (DEMO, 2026-12-03, branch demo/E2-lite from 5aa9b4e; not for merge as is)

- `deployIdle` (KEEPER_ROLE): deploys idle USDC above `bufferTargetBps` (vault, or 1500 with no vault) × NAV. It swaps USDC → ETH through `swapAdapter` (output measured by balance difference; min out = max(params floor, oracle value × (1 − maxSlippageBps))), then adds the largest L at the active range or `targetRange()` through the guarded `_addLiquidity`. It reverts with `NothingToDeploy` (also when the excess is dust) and with `RecentreFirst` when the band has been left. Emits `IdleDeployed` and `HedgeIntentRaised`.
- `recentre` (KEEPER_ROLE), reason 1 only: removes all liquidity, swaps the imbalance of the removed capital through the adapter, then in one unlock reprices the empty pool to the oracle sqrtPrice (zero-liquidity price-limit swap, exact input 1 wei; option (a), demo-approved, the owner confirms tomorrow) and re-adds at `targetRange()`. The guard is re-checked after the add. The buffer is untouched. Emits `Recentred` and `HedgeIntentRaised`.
- `targetRange()`, `shouldRecentre()` (oracle price outside the active band), `setSwapAdapter` (timelock, code required). `receive()` also accepts ETH from the swap adapter. The keeper functions are `nonReentrant` (ReentrancyGuardTransient).
- Still stubbed: `pokeEdge` / edge dwell, the minimum interval between re-centres, and the E4–E6 functions.
- Tests: test/integration/StrategyManagerRecentre.t.sol (9 tests): deployIdle keeps 15 % idle, NAV conserved; recentre from a 3,500–4,000 band at 1,670 ends centred, pool repriced, NAV within the swap cost, buffer untouched; slippage (oracle floor and params floor, with an adapter that doesn't check min out); deadline; keeper-only; not needed.
- Open for the full E2 (the plan's questions 1–6): owner confirmation of option (a) and its T25 implications, backtest-based bounds, min interval, edge dwell.

## Size fix (DEMO, branch demo/E2-lite-size from 24b3b74)

StrategyManager was 28,600 bytes of runtime code, over EIP-170 (24,576), so Unichain Sepolia rejected the deploy. The pure math moved, unchanged, into the external library `src/libraries/StrategyMath.sol` (public functions; forge links and deploys it): `rebalanceSwap` (swap direction, amount and oracle-bounded min out), `liquidityFor`, `targetRangeAt`, `outOfBand`, `positionValue` (NAV of the position from `LPMath.amountsRaw` plus fees), `deviationBps` and `priceWad`. The library takes every input as an argument and touches no storage. StrategyManager keeps all state, checks, swaps and PoolManager calls. No behaviour change: the same 765 tests pass unchanged.

`forge build --sizes`: StrategyManager 23,355 B runtime (margin 1,221 to EIP-170), StrategyMath 7,659 B.
