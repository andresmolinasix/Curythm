# Curated liquidity screens: data layer

The `/vault`, `/strategy`, `/swap`, `/fees`, `/hedge`, `/safety` and `/operator` pages (route group `src/app/(curated)/`)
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
| `useFees()` (Fees) | `riskEngine.riskState()`, `hook.config()`, `hook.surchargePaused()`, `trigger.window() / moveBps() / kWad()`; the hook's `SwapClassified` logs |
| `useHedge()` (Hedge) | `riskEngine.riskState()` (deltaBook, hedgePosition), `riskEngine.hedgeBand() / bandEthPer10kWad()`, `hedgeReporter.latest() / maxReportAge()`; `HedgeIntentRaised` (hook and strategy), `HedgeReported`, `HedgePositionSet` logs. NAV beside it comes from `useStrategy()` |
| `useSafety()` (Safety) | `useOracle()` plus `oracle.quorum() / signerCount() / maxChangeBps() / recoveryRateBps()`, `hook.config()` (alert age, max age, deviation alert), `hook.surchargePaused()`, `strategy.rangeConfig().maxPoolOracleDeviationBps` (NAV guard), `guardian.state()`, `guardian.setBy(1..5)`; the hook's `Alert` / `SurchargePausedSet` and the oracle's `PriceUpdated` / `UpdateHeld` logs |
| `useOperator()` (Operator) | fixture: store actions; chain: `GET /api/operator/status`, `POST /api/operator/<step>` (below) |

`useOracle()` also reads A4's `oracle.heldSince()`. A revert (an oracle deployed
before A4) is shown as "not available", never as an error.

**Fees screen.** "Extra from surcharges" = flagged fees − base fee × flagged
volume (both from `riskState()`), i.e. what the surcharge added on top of the
base fee.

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
after the re-centre. The pages share one local world, so a deposit
raises the buffer on the Strategy page and a swap's fee raises NAV. Writes show
the usual wallet → confirmation status, then update that world; a reload
resets it. Demo controls switch to a new wallet (empty state), trip the NAV
guard and pause deposits; the Swap page can replay the +7 bps move. The safety
controls (on Vault, Strategy and Safety) age the oracle past 330 s (alert) or
360 s (stale: base fee, NAV paused), hold a +3% update (A4 `heldSince`, NAV
paused, admitted after 30 s as the change bound grows), push the pool 15 bps
(alert) or 120 bps (NAV guard) from the oracle, and switch the guardian's
surcharge off. All screens read the same world, so the ticker, the vault, the
strategy and the swap quote react together. The operator panel drives the same
world step by step, or replays the whole run from an empty vault.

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
| `NEXT_PUBLIC_CURATED_RISK_ENGINE` | RiskEngine (IRiskEngine) |
| `NEXT_PUBLIC_CURATED_HEDGE_REPORTER` | hedge reporter (IHedgeReporter; the demo's MockHedgeReporter) |
| `NEXT_PUBLIC_CURATED_TRIGGER` | TimeWindowTrigger (IToxicityTrigger + `window / moveBps / kWad`) |
| `NEXT_PUBLIC_CURATED_GUARDIAN` | Guardian (IGuardian) |

Chain mode uses the app's existing wagmi config, which only knows Unichain
Sepolia (chain id 1301). A local Anvil deployment (31337) would need that
chain added to `src/lib/wagmi.ts`.

## Demo operator (chain mode)

The `/operator` page never signs in the browser. In chain mode it calls route
handlers under `src/app/api/operator/` (code in `operator-server.ts`), which sign
with keys from **server-only** environment variables:

| Variable | Use |
| -------- | --- |
| `OPERATOR_ENABLED` | must be `1`, or every route refuses |
| `OPERATOR_RPC_URL` | RPC of the demo chain; the routes refuse unless its chain id is 1301 (Unichain Sepolia) or 31337 (Anvil) |
| `OPERATOR_KEEPER_KEY` | keeper / trader / relayer: `deployIdle`, `recentre`, `PoolSwapTest.swap`, `MockHedgeReporter.report`, relays `PriceOracle.update` |
| `ORACLE_SIGNER_KEY_A`, `_B`, `_C` | the three oracle signers; each update is signed by `quorum()` of them, sorted by signer address, over `PriceOracle.hashUpdate(u)` (EIP-712 domain `CuratedPriceOracle` / `1`) |

> **Warning: throwaway demo keys only.** Put these in `frontend/.env.local`
> (git-ignored by `.env*` in `frontend/.gitignore`), never with a `NEXT_PUBLIC_`
> prefix, and never reuse a key that holds real funds. The routes never return
> or log a key; `GET /api/operator/status` returns only the keeper's address and
> how many signer keys are set.

Routes: `GET /api/operator/status`; `POST /api/operator/push-price`
(`{ mode: "up" | "down" | "follow" | "custom", bps }`), `deploy-idle`,
`swap` (`{ preset: "buy2000" | "sell0.5" | "sell0.01" }`), `out-of-range`,
`recentre` (checks `shouldRecentre()` first), `report-hedge` (shorts the
current gap: position = hedge − (deltaBookAt(pool) + hedge)). Keeper calls use
`RecentreParams { minAmountOut: 0, swapData: 0x, deadline: now + 60 }`; the
contract applies its own oracle-bounded minimum out.

## Files

- `abis.ts`: minimal ABIs, hand-written from the frozen `src/interfaces/*.sol`.
- `types.ts`: the return shapes (NavBreakdown, Position, OracleState, …).
- `fixtures.ts`: the lifecycle run's numbers ("derived" ones are computed from the printed ones).
- `math.ts`: the vault's preview formulas (10 bps haircut, 12-decimal shares), the fixture fee quote, formatting.
- `addresses.ts`: the source switch and addresses.
- `store.tsx`: the fixture world and its provider (mounted by the `(curated)` layout).
- `useVault.ts`, `useStrategy.ts`, `useOracle.ts`, `useFeeQuote.ts`, `useCuratedLogs.ts`, `useCuratedWrite.ts`, `useClock.ts`: the hooks.
- `useRisk.ts`: `useFees`, `useHedge`, `useSafety`. `useOperator.ts`: the operator panel (fixture actions or the server routes).
- `operator-server.ts`: server-only keeper steps for `src/app/api/operator/[action]/route.ts`.
