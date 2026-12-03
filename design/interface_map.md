# Interface map — ARCHITECTURE v1.4 §4–§11 → `src/interfaces/`

Every rule in ARCHITECTURE §4–§11 maps to a function, event, error, struct or constant in the T0.2 interfaces. Rules with no on-chain surface are marked **off-chain**, with the lane that owns them. File names are relative to `src/interfaces/`.

Status: **frozen at tag `v1-frozen`.** Any change to `src/interfaces/` or `src/libraries/SafeCall.sol` needs a design note in `design/changes/<task-id>.md` and integrator approval.

## Files

| File | Contents |
|---|---|
| `CuratedTypes.sol` | Shared structs, units, wire-format length constants, fee-reason / alert / risk-flag / request / surcharge-mode codes, `SQRT_PRICE_TOLERANCE_BPS` |
| `ICuratedEvents.sol` | `HedgeIntentRaised`, emitted by both the hook and the strategy |
| `ICuratedHook.sol` | The hook's own API; callback rules in NatSpec |
| `IToxicityTrigger.sol` | `multiplier(...) → uint256` (fixed 32-byte return) |
| `IPriceOracle.sol` | `read() → OracleState` (fixed 192-byte return, incl. `sqrtPriceX96`), signed `update` |
| `IRiskEngine.sol` | `recordSwap(...) → RiskUpdate` (fixed 192-byte return), state pushes |
| `IStrategyManager.sol` | Positions, RangePolicy, fallback, NAV, vault hooks (extends `IUnlockCallback`) |
| `ISwapAdapter.sol` | External venue for the strategy's own swaps |
| `ILendingAdapter.sol` | Interface only; off in v1 |
| `ICuratedVault.sol` | ERC-4626 + FIFO queue (extends OZ `IERC4626`) |
| `IHedgeReporter.sol` | Signed, bounded hedge reports |
| `IGuardian.sol` | Four independent flags (`surchargeMode`, `fallbackActive`, `depositsPaused`, `exitMode`); tighten by guardian/monitor, relax by timelock |
| `Roles.sol` | Role ids |
| `../libraries/SafeCall.sol` | Excessively-safe call: exact return length, bounded copy, full gas cap or revert. The only way the hook calls out |

Mocks for each interface are in `test/mocks/`. `FailureModes` gives the oracle, trigger and RiskEngine mocks every failure the hook must survive: revert, revert without data, empty / short / long return, burning all forwarded gas, and a 64 KB returnbomb. For "no code", use any EOA.

## §4 Hook callbacks

| Rule | Surface |
|---|---|
| beforeInitialize: require the dynamic-fee flag | `ICuratedHook` NatSpec; `CuratedHook__NotDynamicFee` |
| … tickSpacing = 60 | `CuratedHook__InvalidTickSpacing` |
| … a registered StrategyManager | `registerStrategyManager`, `strategyManager()`, `StrategyManagerRegistered`; `CuratedHook__StrategyNotRegistered`, `CuratedHook__StrategyAlreadyRegistered` |
| (one pool per hook, v1) | `CuratedHook__PoolAlreadyBound` |
| afterInitialize: init accumulators; bind oracle and trigger | `PoolBound`, `poolKey()`, `poolId()`; oracle/trigger bound through `oracle()`/`trigger()` (`OracleSet`, `TriggerSet`); accumulators start at zero in `IRiskEngine.riskState()` |
| beforeAddLiquidity: revert unless `sender == StrategyManager` | `CuratedHook__NotStrategyManager(sender)`; the strategy adds through `IStrategyManager.unlockCallback` |
| beforeRemoveLiquidity: same gate | same |
| beforeSwap: pricing, fail-open, bounded gas | §5 rows below; `HookConfig.oracleGas`, `triggerGas` |
| afterSwap: fail-open, gas-capped | `HookConfig.riskGas`; `IRiskEngine.recordSwap`, returning exactly `RISK_RECORD_RETURN_LENGTH` |
| … update flagged/unflagged volume and fees, oracle age | `SwapRecord` → `RiskState.{flagged,unflagged}{VolumeUsdc,FeesUsdc}`, `oracleAlertCount`, `oracleStaleCount`, `failOpenCount` |
| … no volatility math on-chain | `IRiskEngine` NatSpec; σ and r computed **off-chain** (G4) |
| … recompute Δ_book from the strategy's positions (no tick walk) | `IRiskEngine.setPosition` (pushed by the strategy), `deltaBookAt`, `RiskUpdate.deltaBook` |
| … emit `SwapClassified` | `ICuratedHook.SwapClassified` (+ `reason` = `FEE_REASON_*`) |
| … emit `HedgeIntent` if \|Δ − hedge\| > band | `RISK_FLAG_HEDGE_NEEDED` → `ICuratedEvents.HedgeIntentRaised(HedgeIntent)` |
| … emit `OutOfRange` when the tick leaves the band | `RISK_FLAG_LEFT_RANGE` + `RiskUpdate.tickLower/Upper` → `ICuratedHook.OutOfRange` |
| … emit `Alert` on staleness | `ICuratedHook.Alert` with `ALERT_ORACLE_AGE` (> `oracleAlertAge`, 330 s) and `ALERT_ORACLE_STALE` (> `maxOracleAge`, 360 s). The 1 s / 2 s values in `CuratedTypes` comments are pre-v1.5 defaults; the fields are unchanged |
| Not in v1: return-delta, JIT, custom curve, fee skimming | v1 flag set (`test/mocks/NoOpV1Hook.sol` `V1_FLAGS`; `HookMiner.t.sol` checks no return-delta flag); liquidity gate prevents JIT |

## §5 Pricing

| Rule | Surface |
|---|---|
| Oracle read through a low-level gas-capped `staticcall` | `SafeCall.staticcallExact(oracle, oracleGas, read(), 192)`; `HookConfig.oracleGas` |
| `!ok` or `length != ORACLE_RET_LEN` → base fee | `ORACLE_READ_RETURN_LENGTH` (192); `FEE_REASON_ORACLE_FAILED`, `ALERT_ORACLE_FAILED` |
| Fixed-size returns so the length can be checked | `OracleState`/`LastMove` are static and **full-width** (`uint256`/`int256` only), so any 192-byte payload decodes without reverting (`WireFormatTest.testFuzz_anyOracleSizedPayloadDecodes`) |
| Stale (`block.timestamp − o.ts > maxOracleAge`) → base fee | `HookConfig.maxOracleAge`; `FEE_REASON_ORACLE_STALE` |
| Trigger through a gas-capped `staticcall`, `length != 32` → base fee | `IToxicityTrigger.multiplier → uint256`; `TRIGGER_RETURN_LENGTH`; `HookConfig.triggerGas`; `FEE_REASON_TRIGGER_FAILED` |
| `fee = clamp(baseFee × m, minFee, maxFee)` | `HookConfig.{baseFee,minFee,maxFee,maxMultiplierWad}` (m is capped at `maxMultiplierWad` first) |
| `return fee \| OVERRIDE_FEE_FLAG` | `ICuratedHook` NatSpec (v4 `LPFeeLibrary.OVERRIDE_FEE_FLAG`) |
| Cover no-code, malformed return and out-of-gas | `SafeCall` exact length check (`test_staticcallExact_noCode`), gas cap (`test_gas_safeCall_forwardsTheFullCap`); one named test per failure mode in `SafeCall.t.sol` (listed in `.github/coverage-assembly-allowlist.txt`) |
| Gas caps leave enough for the hook to return (63/64) | `SafeCall.requiredGas(cap) = cap·64/63 + 5000`; below it the call reverts `SafeCall__InsufficientGas` (a swapper can't starve the callee to skip the surcharge, T22); `HookConfig` gas fields bounded by the setter (D5) |
| Same pattern for every external call in afterSwap | `SafeCall.callExact(risk, riskGas, recordSwap(...), 192)`; `RISK_RECORD_RETURN_LENGTH`, `RiskUpdate` full-width; `ALERT_RISK_FAILED` |
| No unbounded return-data copy | `SafeCall`: no output buffer, `returndatasize()` checked, exactly the expected bytes copied (`test_returnBomb_boundedGas_vsNaive`) |
| Direction: up-move → ETH buys (`zeroForOne == false`); down-move → ETH sells | `IToxicityTrigger` NatSpec; `LastMove.direction` ∈ {+1, −1, 0} |
| Trigger modules (TimeWindow default; Gap; CounterMove off; Composite later) | Implementations of `IToxicityTrigger` (Lane B) |
| Triggers swappable by governance without redeploying the pool | `ICuratedHook.setTrigger` (timelock), `TriggerSet` |
| The strategy's own swaps never use this pool | `ISwapAdapter` NatSpec; `IStrategyManager` NatSpec |
| Quoters see the fee (depth-bootstrapping gate, §13) | `ICuratedHook.quoteFee` (extra; not in §5) |

## §6 Oracle

| Rule | Surface |
|---|---|
| Price = Binance ETHUSDT ÷ smoothed USDCUSDT | `OracleState.price` (USDC per ETH, 1e18); computation **off-chain** (G1) |
| Last-move record: timestamp, sign, size | `LastMove{timestamp, direction, sizeBps}` |
| Pool-orientation price for the hook | `OracleState.sqrtPriceX96` / `PriceUpdate.sqrtPriceX96`; validated on `update` against `price` within `SQRT_PRICE_TOLERANCE_BPS` (1 bp), `PriceOracle__SqrtPriceMismatch` |
| Price stale > 360 s → base fee; signal judged by `lastMove` age vs W (v1.5) | `HookConfig.oracleAlertAge` (330 s) / `maxOracleAge` (360 s); `IPriceOracle.isStale(maxAge)`; trigger reads `LastMove.timestamp` |
| Pushed on signal, deviation (10 bps) and heartbeat (300 s) by N-of-M signed updaters (v1.5) | `IPriceOracle.update(PriceUpdate, bytes[] signatures)`, `hashUpdate`, `quorum()`/`setQuorum`; `Roles.ORACLE_SIGNER_ROLE`; errors `QuorumNotMet`, `UnauthorizedSigner`, `DuplicateSigner`, `SignersNotSorted` |
| Updates ordered before swaps (priority fees, several updaters) | **Off-chain** (G1). On-chain: permissionless relay of signed payloads lets several relayers race |
| Per-update bounds | `maxChangeBps`/`setMaxChangeBps`, `ChangeTooLarge`; monotonic `NonMonotonicTimestamp`; `maxFutureDrift`, `TimestampInFuture`; `InvalidLastMove` |
| Sanity check vs pool price | `HookConfig.maxPoolOracleDeviationBps` → `ALERT_POOL_ORACLE_DEVIATION`; `RangeConfig.maxPoolOracleDeviationBps` → `StrategyManager__PoolOracleDeviation` (NAV guard) |
| Operating cost measured on the target chain | **A3** (`design/gas.md`) |

## §7 Range management

| Rule | Surface |
|---|---|
| Fixed width (≈ −4.6% / +4.3%), a parameter | `RangeConfig.widthBelowBps/widthAboveBps`, `setRangeConfig`, `targetRange()` |
| Re-centre when out of band, or within `edgeBuffer` for `T_edge` | `shouldRecentre() → (needed, reason)`, `RangeConfig.edgeBufferBps/edgeDwell`, `pokeEdge()`, `EdgeDwellStarted/Cleared` |
| Checked every minute; `OutOfRange` as a wake-up | **Off-chain** range keeper (G2) + `ICuratedHook.OutOfRange` |
| Method A: remove → external swap (slippage bound) → re-add centred | `recentre(RecentreParams{minAmountOut, swapData, deadline})`, `ISwapAdapter.swap`, `RECENTRE_METHOD_A`, `Recentred`, `SlippageExceeded`, `DeadlineExpired` |
| Private submission (anti-sandwich) | **Off-chain** (G2); on-chain bound = `minAmountOut` + `maxSlippageBps` |
| Method B: one-sided re-centre | `RECENTRE_METHOD_B` in `RangeConfig.method` (off by default) |
| Hedge coupling: `HedgeIntent` right after a re-centre | `IStrategyManager` is `ICuratedEvents` → `HedgeIntentRaised` |
| Volatility interaction (cost capped by the fallback) | §8 surfaces |

## §8 Fallback and idle capital

| Rule | Surface |
|---|---|
| Activation only via kill criteria or the guardian | `IStrategyManager.setFallbackActive(true)` (guardian) / `(false)` (timelock), `FallbackActiveSet`; `IGuardian.activateFallback` / `deactivateFallback` (timelock) |
| Hourly r = σ_1h/σ_fee,24h computed off-chain; r > θ_pull → remove; ≤ → restore | **Off-chain** monitor (G4) → `pull()` / `restore(RecentreParams)`; `LiquidityPulled`, `LiquidityRestored`; `FallbackNotActive`, `NothingToRestore` |
| Pulled capital held as plain ETH/USDC in the strategy | `isPulled()`, `idleEth()`, `idleUsdc()`; included in `nav()` |
| Exit: pull and stay pulled | `IStrategyManager.setExitMode` (guardian via `IGuardian.enterExit`), `exitMode()`, `ExitModeSet`; `restore` reverts `StrategyManager__ExitMode` |
| Lending: interface only, off in v1; liquidity checked before deposits | `ILendingAdapter` (`availableLiquidity`), `IStrategyManager.setLendingAdapter(adapter, enabled)`, `lendingEnabled()` |
| No stable pools | No surface (by omission) |

## §9 Vault and accounting

| Rule | Surface |
|---|---|
| ERC-4626 only, asset USDC | `ICuratedVault is IERC4626` |
| One class, Market-neutral | One vault; no class parameter |
| NAV = LP + idle at the oracle price + hedge equity + margin in transit − costs | `IStrategyManager.nav() → NavBreakdown` (`marginInTransit`), `totalNav()`; `ICuratedVault.totalAssets()` = `strategy.totalNav()`; `IHedgeReporter.hedgeEquity()` |
| Deposits/withdrawals rejected if pool vs oracle deviation > bound | `nav()`/`totalNav()` revert `StrategyManager__PoolOracleDeviation` / `OracleStale`; `hedgeEquity()` reverts when the report is stale |
| Deposits: USDC only, synchronous; deployed at the next re-centre or in batches | `deposit`/`mint` → `IStrategyManager.onDeposit`, `DepositReceived`; `deployIdle`, `IdleDeployed` |
| USDC buffer target (15%, 10–20%) | `bufferTargetBps()`/`setBufferTargetBps`, `BufferTargetSet`; buffer = `IStrategyManager.idleUsdc()` |
| Instant withdrawals while the buffer covers them; `maxWithdraw`/`maxRedeem` report only that | `ICuratedVault` NatSpec (compliance); `IStrategyManager.payWithdrawal`, `WithdrawalPaid`, `InsufficientIdleUsdc` |
| Queue: `requestRedeem` locks shares; keeper reduces hedge and position; `processQueue`; `claim`; FIFO; no cancellation | `requestRedeem`, `processQueue(maxRequests)`, `claim`, `getRequest`, `queueHead/Tail`, `pendingShares`, `reservedAssets`; events `RedeemRequested/Processed/Claimed`; `IStrategyManager.reducePosition`; `RedeemRequest.requestedAt/processedAt` |
| Queued shares priced at processing | `processQueue` uses `previewRedeem` at the current NAV (decision 6) |
| Maximum queue processing time (configurable) | `maxQueueDelay()`/`setMaxQueueDelay` (24 h default, 1 h–7 d), `MaxQueueDelaySet`, `isOverdue(id)`; overdue head → `processQueue` callable by anyone, else `CuratedVault__NotKeeperAndNotOverdue` (sequences S9) |
| Slippage protection in the router (no ERC-5143) | No surface (by omission) |
| Inflation attack: dead shares, virtual offset | `ICuratedVault` NatSpec (E5) |
| Deposit cap | `depositCap()`/`setDepositCap`, `DepositCapSet`, `DepositCapExceeded` |
| Invariant: vault NAV = strategy NAV; rounding favours the vault | The strategy holds every asset except reserved claims, so `totalAssets() == strategy.totalNav()` (`MockVaultFlowTest`); rounding is E5 |

## §10 Hedge

| Rule | Surface |
|---|---|
| One perp position for the vault's Δ; band 0.5 ETH per $10K | `IRiskEngine.bandEthPer10kWad()`/`setHedgeBand`, `hedgeBand()`; `HedgeIntent` |
| Keeper executes; fills reported on-chain (signed, bounded) | `IHedgeReporter.report(HedgeReport, signature)`, `hashReport`, bounds `setBounds`; errors `InvalidSignature`, `StaleNonce`, `EquityChangeOutOfBounds`, `PositionChangeOutOfBounds`, `CumulativeDecreased`; `Roles.HEDGE_REPORTER_ROLE` |
| Venue margin balance reported | `HedgeReport.marginBalanceUsdc`, `cumulativeDepositsUsdc`, `cumulativeWithdrawalsUsdc`; `HedgeReported` |
| Hedge equity enters NAV | `IHedgeReporter.hedgeEquity()` → `NavBreakdown.hedgeEquity` |
| Hedge position enters Δ_book − hedge | `IRiskEngine.setHedgePosition` (called by the reporter) |
| Queued withdrawals: hedge first, then position, then queue | Ordering **off-chain** (G3); on-chain calls `reducePosition` → `processQueue` |
| Margin is vault capital (no on-chain Reserve in v1; first-loss Reserve deferred); top-up rule (README §11 F5) | Keeper flow (sequences S13): `IStrategyManager.sendMarginToVenue` / `returnMarginFromVenue`, `marginSent()/marginReturned()`, `venueDepositAddress`/`setVenueDepositAddress` (timelock), `maxMarginTransferUsdc`/`setMaxMarginTransfer`; events `MarginSentToVenue/ReturnedFromVenue`; errors `MarginTransferTooLarge`, `VenueNotSet`; top-up decision **off-chain** (G3) |
| Trust disclosure: venue operated off-chain | `IHedgeReporter` NatSpec |

## §11 Safety, kill switches, governance

| Rule | Surface |
|---|---|
| Fail-open: oracle/trigger error → base fee; swaps never revert | §5 rows; `FEE_REASON_*`; `ALERT_*` |
| Guardian: pause surcharge | `IGuardian.tightenSurcharge(SURCHARGE_MODE_OFF)` → `ICuratedHook.setSurchargePaused(true)`; `FEE_REASON_SURCHARGE_PAUSED` |
| Guardian: lower k | `IGuardian.tightenSurcharge(SURCHARGE_MODE_REDUCED)` → `ICuratedHook.setMaxMultiplier(reducedMultiplierWad)` (guardian: only lower); `CuratedHook__NotRiskReducing` |
| Guardian: activate fallback | `IGuardian.activateFallback` → `IStrategyManager.setFallbackActive(true)` |
| Guardian: pause deposits | `IGuardian.pauseDeposits` → `ICuratedVault.setDepositsPaused(true)` |
| Monitor → governance (kept share < 75% → k = 1.5; < 50% → surcharge off + fallback; markout < 0 → fallback; 30-day P&L → pause deposits; 90-day P&L → exit) | Independent flags in `GuardianState`; tighten calls on `GuardianC` by `GUARDIAN_ROLE` (multisig) or `MONITOR_ROLE`, one per flag (`tightenSurcharge`, `activateFallback`, `pauseDeposits`; `enterExit` multisig only); provenance `setBy(flag)` (`SET_BY_*`, `GUARDIAN_FLAG_*`); only `GuardianC` holds `GUARDIAN_ROLE` on targets; `Guardian__NotTightening`; metrics **off-chain** (G4) from `RiskState` and events (sequences S11) |
| Parameters through the timelock; bounds enforced in code | Every setter is documented as timelock (`DEFAULT_ADMIN_ROLE`); `*ParameterOutOfBounds` errors; `IGuardian` relax calls (`relaxSurcharge`, `deactivateFallback`, `unpauseDeposits`) follow provenance: the multisig clears monitor-set flags, the timelock the rest; `leaveExit` and `setReducedMultiplier` are timelock-only |
| Keeper revocation (F1) | `IGuardian.revokeKeeper(keeper, reason)` (multisig) → `IStrategyManager.revokeKeeper`, `ICuratedVault.revokeKeeper`; `KeeperRevoked`; revoke only, granting stays with the timelock |
| Withdrawals | Never role-pausable; only automatic price-safety reverts (stale oracle, held update, stale hedge report) |
| Liquidity gate | §4 rows |
| Threat model | `design/threat_model.md` |

## Decisions (accepted at the freeze review)

1. **Full-width wire types.** `OracleState`, `LastMove` and `RiskUpdate` use only `uint256`/`int256`, so no valid-length payload can make `abi.decode` revert inside the hook.
2. **RiskEngine is a separate contract**, called through `SafeCall.callExact` with its own gas cap.
3. **Guardian flags live in `IGuardian`**: four independent flags, each with its own Route v1 §5 trigger. RiskEngine stays a pure accumulator.
4. **The USDC buffer is held by the strategy**, so vault NAV = strategy NAV. The vault holds only USDC reserved for processed-but-unclaimed requests.
5. **"Lower k" is a global `maxMultiplierWad` cap on the hook**, set to `reducedMultiplierWad` (1.5×) in REDUCED mode.
6. **Queued shares are priced when processed**, with a configurable maximum queue time (`maxQueueDelay`); an overdue head opens `processQueue` to anyone.
7. **`quoteFee`** on `ICuratedHook` for quoters and aggregators (§13 depth-bootstrapping gate).
8. **Oracle publishes `sqrtPriceX96`** in pool orientation, validated against `price` on each update; `read()` is 192 bytes.
9. **No on-chain Reserve in v1.** Margin is vault capital, moved by the hedge keeper and reported with cumulative counters; first-loss Reserve deferred to v1.1+.
10. **One `SafeCall` library** for every hook call-out (exact length, bounded copy, full cap or revert).

## Test data

`test/fixtures/vectors.json` (README §12, with `reference` values from `test/reference/lp_math.py` via `gen_vectors.py`) is what C1 matches. `test/fixtures/route_v1_targets.json` (I3) comes later. `research/` stays local and git-ignored.
