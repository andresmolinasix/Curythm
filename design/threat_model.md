# Threat model — Curated Liquidity Hook v1

Scope: the on-chain contracts behind the T0.2 interfaces, plus the off-chain keepers, oracle updaters and hedge venue they trust. ARCHITECTURE §11 lists eight threats; all are here (T1–T8), along with others raised in the T0.1/T0.2 reviews. **I4 must have at least one test per threat ID** (BACKLOG §4). The test names below are the expected ones.

## Assets and what "loss" means

| Asset | Loss |
|---|---|
| Vault capital (USDC deposits → LP position, idle tokens, hedge margin) | LPs lose principal or yield; NAV mispriced in someone's favour |
| Fee edge (the surcharge on with-move flow) | Arbitrageurs escape the surcharge, so the route's profit disappears |
| Swapper liveness | Swaps through the pool revert or are griefed (routers stop sending flow) |
| Governance integrity | Parameters or roles changed outside the timelock / guardian bounds |

## Trust assumptions (v1)

| Party | Trusted for | Not trusted for |
|---|---|---|
| Timelock / governance | Parameters within code bounds, role grants, de-escalation | Anything faster than the timelock delay |
| Guardian | Risk-reducing actions only | Raising risk (raising k, unpausing, deactivating fallback, de-escalating) |
| Oracle signers (N-of-M) | Honest price when a quorum is honest | Any single signer; ordering of their updates relative to swaps |
| Keepers (range, hedge) | Liveness; choosing swap routes within slippage bounds | Pricing NAV (bounded by oracle + reports); moving funds outside the strategy |
| Hedge reporter key | Reporting the venue state within bounds | Arbitrary equity jumps (bounded per report) |
| Hedge venue (Hyperliquid, off-chain account) | Custody of margin | **Trusted in v1 by disclosure** (ARCHITECTURE §10) |
| Swappers, LPs, routers, other contracts | Nothing | — |

## Threats

### ARCHITECTURE §11 list

| ID | Threat | Vector | Impact | Mitigation (surface) | I4 test |
|---|---|---|---|---|---|
| T1 | **Oracle staleness** | Updaters down, L2 sequencer pause, chain congestion | Surcharge off when it matters (edge lost); NAV mispriced | `maxOracleAge` (2 s hard) → base fee (fail-open, never revert); `Alert(ORACLE_AGE/STALE)`; `RiskState.oracle{Alert,Stale}Count` → monitor kill criteria (> 1 s on > 5% of swaps; > 2 s sustained → pull); NAV reverts when stale (`StrategyManager__OracleStale`) so deposits and withdrawals stop | `test_staleOracle_baseFee_noRevert`, `test_staleOracle_blocksDepositsAndWithdrawals` |
| T2 | **Oracle manipulation / compromised signers** | < quorum keys compromised; bad Binance print; USDC depeg | Wrong surcharge direction; NAV mispriced → deposit/withdraw arbitrage | N-of-M quorum with distinct sorted signers; `maxChangeBps` per update; monotonic timestamps; `maxFutureDrift`; price uses smoothed USDCUSDT; pool–oracle deviation guard on NAV (`maxPoolOracleDeviationBps`) and `Alert(POOL_ORACLE_DEVIATION)` | `test_oracle_rejectsBelowQuorum`, `test_oracle_rejectsOverBound`, `testFuzz_oracle_cannotJumpBeyondBound` |
| T3 | **Ordering race** | A swap lands before the update that would surcharge it (same second, earlier in the block) | Edge leaks on with-move flow | Off-chain: several updaters, priority fees, sub-block streams (G1). On-chain: permissionless relay of signed payloads; freshness per whole second. Residual risk measured in the pilot (oracle-race losses) | `test_race_swapBeforeUpdate_paysBase` (documents the leak), replay metric in I3 |
| T4 | **Timing games: waiting out W** | Arbitrageur delays the trade until the last move is older than W (12 s) | Surcharge avoided; strategic response degrades the edge | §13 strategic-response gate; `GapTrigger` as the fallback default; trigger swappable via `setTrigger` (timelock); kill criteria on kept share | `test_waitOutW_paysBase_andGapTriggerCatchesDeviation` |
| T5 | **Sandwiching re-centre swaps** | Searcher front-runs the strategy's external swap | Re-centring costs more | Swaps only on external venues through `ISwapAdapter`; `minAmountOut` + `maxSlippageBps` checked by the strategy itself; `deadline`; private submission (G2) | `test_recentre_revertsOnSlippage`, `test_recentre_revertsAfterDeadline` |
| T6 | **NAV manipulation via the pool price** | Push the pool price, then deposit/withdraw at a NAV computed from it | Value transfer from LPs | NAV values everything at the **oracle** price, not the pool price; deposits and withdrawals rejected when the pool–oracle deviation > bound; hedge equity reverts when stale | `test_nav_usesOraclePrice`, `test_deposit_revertsOnPoolOracleDeviation` |
| T7 | **Keeper failure** | Range, hedge or queue keeper offline | Out-of-range position (no fees, max Δ); unhedged Δ; queued withdrawals stuck | `OutOfRange` and `HedgeIntentRaised` events for alerting; `shouldRecentre()` is public; `pokeEdge()` is permissionless; several keepers can hold KEEPER_ROLE; withdrawals from the buffer don't need a keeper; NAV guard on stale hedge reports | `test_keeperDown_instantWithdrawalsStillWork`, `test_staleHedgeReport_blocksNav` |
| T8 | **Venue failure / margin call** | Hyperliquid outage, liquidation, funding spike | Hedge equity lost; Δ unhedged | Reserve margin (off-chain in v1), band and top-up rule (README §11 F5); bounded equity changes per report (big losses arrive in bounded steps, each visible); kill criteria (P&L) → pause deposits / exit | `test_hedgeReport_rejectsEquityJumpBeyondBound`, `test_largeLoss_reportedInSteps` |
| T9 | **Governance abuse** | Malicious proposal; compromised guardian | Parameters pushed to dangerous values; funds redirected | All parameters behind `TimelockController`; bounds enforced in code (`*ParameterOutOfBounds`); guardian limited to risk-reducing actions (`NotRiskReducing`, `MultiplierNotLower`); de-escalation timelock-only; no function moves vault funds to arbitrary addresses | `test_guardianCannotRaiseRisk`, `test_settersOnlyTimelock`, `testFuzz_boundsEnforced` |
| T10 | **Depth too low to attract routed flow** | Vault TVL in range too small; routers skip the dynamic-fee pool | Little volume, little fee income | §13 depth-bootstrapping gate (minimum pilot TVL, quoter/aggregator checks); `quoteFee` view for quoters | Pilot metric (no unit test); `test_quoteFee_matchesBeforeSwap` |

### Implementation threats raised in T0.1–T0.2

| ID | Threat | Vector | Impact | Mitigation (surface) | I4 test |
|---|---|---|---|---|---|
| T11 | **Hook revert DoS** | Oracle/trigger/RiskEngine reverts, has no code, returns malformed data or burns gas | Every swap reverts: pool unusable | Low-level calls with gas caps and **exact** return-length checks (`ORACLE_READ_RETURN_LENGTH`, `TRIGGER_RETURN_LENGTH`, `RISK_RECORD_RETURN_LENGTH`); full-width wire types so decoding can't revert; post-decode validation fails open | Each S4 row against `FailureModes` (`test_failOpen_<mode>_<target>`) |
| T12 | **Returnbomb** | Callee returns a huge payload | Hook runs out of gas copying return data | Check `returndatasize()` before `returndatacopy`; copy only the expected bytes (CuratedTypes NatSpec) | `test_returnbomb_oracle_and_trigger` |
| T13 | **Gas cap too low / 63/64 rule** | Cap starves a correct callee, or leaves the hook too little gas to finish | Silent base fee on every swap, or hook OOG | Caps are parameters with code bounds (D5); gas budget documented (D3/D4, I5); `failOpenCount` makes silent failures visible to the monitor | `test_gasCaps_normalPathFits`, `test_lowOuterGas_swapStillSucceeds` |
| T14 | **Third-party liquidity / JIT** | Anyone adds liquidity to the hooked pool | Fee income diluted; JIT extraction | `beforeAdd/RemoveLiquidity` revert unless `sender == strategyManager()` | `test_thirdPartyAddLiquidity_reverts` |
| T15 | **Vault inflation / donation attack** | First depositor donates to skew share price | Later depositors lose to rounding | OZ virtual shares (`_decimalsOffset`) + dead shares seeded at deployment; rounding favours the vault | `test_inflationAttack_unprofitable` |
| T16 | **Queue griefing** | Many tiny `requestRedeem`s | `processQueue` gas grows; FIFO blocked | `processQueue(maxRequests)` is bounded per call; minimum request size (E5 decision); strict FIFO keeps order | `test_queue_manySmallRequests_processInBatches` |
| T17 | **Double redemption of queued shares** | Transfer or redeem shares already queued | Paid twice | Shares moved into vault custody on `requestRedeem`; status machine PENDING → CLAIMABLE → CLAIMED | `invariant_queuedSharesLocked`, `test_claimTwice_reverts` |
| T18 | **Reentrancy through native ETH** | Strategy or adapter sends ETH to a contract that re-enters | Accounting corruption | `ReentrancyGuardTransient` on strategy/vault entry points; checks-effects-interactions; the adapter's output is checked by the strategy | `test_reentrancy_viaEthReceiver_reverts` |
| T19 | **Stale-NAV arbitrage around hedge reports** | Deposit just before a large negative report, withdraw just before a positive one | Value transfer between LPs | Hedge reports bounded per update; `maxReportAge`; NAV reverts on a stale report; deposits and withdrawals use the same guarded NAV | `test_navArbitrage_aroundReports_bounded` |
| T20 | **Wrong EVM target at deployment** | Contracts built for `osaka` deployed on a chain without it | Deployment fails, or opcodes misbehave | I6 pre-deployment hardfork check; rebuild with `prague` and re-run the tests if Osaka isn't confirmed (BACKLOG I6) | I6 checklist (no unit test) |
| T21 | **Kill state inconsistent with actions** | Escalation recorded but its actions not applied (or the reverse) | False sense of safety | `IGuardian` applies actions atomically with the state change; events for each action | `test_escalate_appliesActionsAtomically` |

## Residual risks accepted for v1

- **Ordering race (T3)** can't be eliminated on-chain. It is measured live, and the kill criteria act on it.
- **Venue custody (T8)** is off-chain and trusted by disclosure. HyperEVM + CoreWriter is the v2 path.
- **Strategic response (T4)** is a research gate (§13), not a code fix.
- **Volume elasticity** (Route v1 §7.1) is an economic risk, handled by the kill criteria rather than code.
