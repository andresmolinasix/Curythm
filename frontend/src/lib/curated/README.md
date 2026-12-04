# Curated liquidity screens: data layer

The `/vault`, `/strategy` and `/swap` pages (route group `src/app/(curated)/`)
show the Curated Liquidity Hook: an ERC-4626 vault over USDC that is the only
liquidity provider of a native ETH / USDC Uniswap v4 pool, a StrategyManager
that runs one concentrated range, and a hook that surcharges swaps right after a
signed oracle move.

Each screen reads through one hook per source; every hook returns the same
typed shape (`types.ts`, matching the contract return values) from either
fixtures or the chain.

| Hook | Contract calls (chain mode) |
| ---- | --------------------------- |
| `useVault()` | `vault.totalAssets / totalSupply / depositCap / depositsPaused / bufferTargetBps / balanceOf / maxRedeem / maxWithdraw`, `strategy.idleUsdc`, `usdc.balanceOf / allowance`; `Deposit` / `Withdraw` logs |
| `useVaultPreview(kind, amount)` | `vault.previewDeposit` / `vault.previewRedeem` |
| `useStrategy()` | `strategy.nav / activePosition / targetRange / shouldRecentre / rangeConfig`, `vault.bufferTargetBps`; `Recentred`, `IdleDeployed`, `DepositReceived`, `WithdrawalPaid` and the hook's `OutOfRange` logs |
| `useOracle()` | `oracle.read()`, `hook.poolId()`, `StateView.getSlot0(poolId)` |
| `useFeeQuote(zeroForOne, amountSpecified)` | `hook.quoteFee` (every second); the countdown uses `oracle.read().lastMove` and the 12 s window |
| `useSwapActivity()` | the hook's `SwapClassified` logs |

Writes (`useCuratedWrite`): `usdc.approve`, `vault.deposit`, `vault.redeem`,
`usdc.mint` (test faucet), and swaps through v4-core `PoolSwapTest.swap` with
the key from `strategy.poolKey()`. In chain mode they go through the reference
`useGuardedWrite` (network check, dry run, gas margin).

**NAV guard.** `totalAssets()`, `nav()`, `targetRange()` and `shouldRecentre()`
revert while the oracle is stale or the pool is too far from it. The hooks
report that as `status: "guard"` and the screens show "Paused by the price
safety guard", not an error.

## Source switch

| Variable | Values |
| -------- | ------ |
| `NEXT_PUBLIC_CURATED_SOURCE` | `fixture` (default) or `chain` |

**Fixture mode** (`fixtures.ts`, `store.tsx`) uses the numbers of the real
lifecycle run (`test/e2e/Lifecycle.t.sol` on `demo/lifecycle`), in the state
after the re-centre. The three pages share one local world, so a deposit
raises the buffer on the Strategy page and a swap's fee raises NAV. Writes show
the usual wallet → confirmation status, then update that world; a reload
resets it. Demo controls switch to a new wallet (empty state), trip the NAV
guard and pause deposits; the Swap page can replay the +7 bps move.

**Chain mode** reads the addresses below. They are inlined at build time, so
restart `npm run dev` after changing them.

| Variable | Contract |
| -------- | -------- |
| `NEXT_PUBLIC_CURATED_VAULT` | CuratedVault (ICuratedVault) |
| `NEXT_PUBLIC_CURATED_STRATEGY` | StrategyManager (IStrategyManager) |
| `NEXT_PUBLIC_CURATED_HOOK` | CuratedHook (ICuratedHook) |
| `NEXT_PUBLIC_CURATED_ORACLE` | PriceOracle (IPriceOracle) |
| `NEXT_PUBLIC_CURATED_USDC` | the vault asset (test USDC with an open `mint` for the faucet) |
| `NEXT_PUBLIC_CURATED_STATE_VIEW` | Uniswap v4 StateView (pool price) |
| `NEXT_PUBLIC_CURATED_SWAP_ROUTER` | v4-core PoolSwapTest (swaps) |

Chain mode uses the app's existing wagmi config, which only knows Unichain
Sepolia (chain id 1301). A local Anvil deployment (31337) would need that
chain added to `src/lib/wagmi.ts`.

## Files

- `abis.ts`: minimal ABIs, hand-written from the frozen `src/interfaces/*.sol`.
- `types.ts`: the return shapes (NavBreakdown, Position, OracleState, …).
- `fixtures.ts`: the lifecycle run's numbers ("derived" ones are computed from the printed ones).
- `math.ts`: the vault's preview formulas (10 bps haircut, 12-decimal shares), the fixture fee quote, formatting.
- `addresses.ts`: the source switch and addresses.
- `store.tsx`: the fixture world and its provider (mounted by the `(curated)` layout).
- `useVault.ts`, `useStrategy.ts`, `useOracle.ts`, `useFeeQuote.ts`, `useCuratedLogs.ts`, `useCuratedWrite.ts`, `useClock.ts`: the hooks.
