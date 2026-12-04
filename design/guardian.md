# Guardian: triggers, flags and relax paths (F4)

Source of the thresholds: the Route v1 §5 kill criteria as published in `IGuardian` (NatSpec table) and ARCHITECTURE
§11. This file only maps them to the Guardian contract (`src/Guardian.sol`, F3); it adds no new numbers. Roles and
provenance rules: `design/roles.md` §2–§4. Owner decisions referenced: F1 (provenance, monitor scope, keepers),
F3 (saved cap, reduced multiplier timing, deposits during exit), F4 (2026-12-04: the 90-day exit trigger is an alert
to the multisig).

## 1. Trigger table

The off-chain monitor (G4) computes every metric. "Caller" is who calls the Guardian when the threshold is crossed:
the **monitor** bot (MONITOR_ROLE) or the guardian **multisig** (GUARDIAN_ROLE). The monitor alerts the multisig on
every crossing.

| Metric (monitor) | Threshold | Flag → Guardian call | Caller | Target effect (same tx) | Relax |
|---|---|---|---|---|---|
| Kept share of flagged volume | < 75 % for 2 weeks | `surchargeMode` NORMAL → REDUCED: `tightenSurcharge(REDUCED)` | monitor (or multisig) | hook `setMaxMultiplier(min(reducedMultiplierWad, cap))`, k = 1.5 by default; the previous cap is saved | `relaxSurcharge(NORMAL)`: restores the saved cap if the hook cap is still the applied one |
| Kept share of flagged volume | < 50 % | `surchargeMode` → OFF: `tightenSurcharge(OFF)`, **and** `fallbackActive`: `activateFallback` | monitor (or multisig) | hook `setSurchargePaused(true)` (from NORMAL also the REDUCED step); strategy `setFallbackActive(true)` | `relaxSurcharge`, `deactivateFallback` |
| 60 s markout of flagged swaps (after surcharge) | < 0 over a rolling 2 weeks | `fallbackActive`: `activateFallback` | monitor (or multisig) | strategy `setFallbackActive(true)` (regime overlay: pull in volatile hours) | `deactivateFallback` |
| Oracle age at swap | > 2 s sustained | `fallbackActive`: `activateFallback` | monitor (or multisig) | as above | `deactivateFallback` |
| Rolling 30-day hedged P&L | < 0 for 2 consecutive months | `depositsPaused`: `pauseDeposits` | monitor (or multisig) | vault `setDepositsPaused(true)`; withdrawals stay open | `unpauseDeposits` (not while in exit mode: `Guardian__ExitModeActive`) |
| Rolling 90-day hedged P&L | < 0 with the 95 % CI excluding 0 | `exitMode`: `enterExit` | **multisig only**; the monitor raises an **alert** and never calls it (F1) | strategy `setExitMode(true)` (pull, block restore); vault `setDepositsPaused(true)` if not already paused; withdrawals stay open | `leaveExit`: **timelock only**; deposits stay paused until `unpauseDeposits` |

Not Guardian flags (no Guardian call; listed so the monitor's alert set is complete):

| Metric | Action | Who |
|---|---|---|
| Oracle age above the alert/stale thresholds at swap time | stale oracle → base fee on-chain (fail-open, hook); alert | hook (automatic), monitor alert |
| r = σ_1h / σ_fee,24h > θ_pull (0.5) at the hour start, while the regime overlay is active | pull for the hour | keeper (strategy `pull`/`restore`, E4) |
| Unflagged (organic) volume falling against its pre-launch level | review the trigger's false positives | owner / multisig (no on-chain action) |
| Hedge gap \|Δ_book − hedge\| above the band | rebalance the perp | hedge keeper |
| Funding paid, basis pool vs venue, margin ratio (README §11 F3–F5) | freeze / top up / unwind | hedge keeper, timelock |
| A keeper key misbehaves | `revokeKeeper(keeper, reason)`: revokes KEEPER_ROLE on strategy and vault (never grants) | multisig only |

## 2. Relax rules (summary of `design/roles.md` §3)

- Timelock: may relax anything.
- Multisig: may relax a flag (or surcharge step) only when every step being cleared was set by the monitor.
- Monitor: never relaxes.
- Exit mode: entered by the multisig only, so leaving it is always the timelock.
- Re-asserting a set flag reverts for everyone; provenance never changes on re-assertion.

## 3. Independence (T21)

Each Guardian call changes one flag and calls only that flag's target, in the same transaction; a target revert
reverts the call, so a flag and its target never disagree. The two compound actions are explicit: OFF from NORMAL
applies both surcharge steps, and `enterExit` also pauses deposits. Tests:

| Where | Tests |
|---|---|
| Mocks (F3) | `test/unit/Guardian.t.sol`: `test_eachFlag_appliesOnlyItsAction`, `test_flagsIndependent`, `test_targetReverts_*`; invariant `invariant_flagsMatchTargets` |
| Real hook (F3/F2b) | `test/unit/Guardian.hook.t.sol` |
| Real StrategyManager (F4a) | `test/integration/GuardianRealTargets.t.sol`: revokeKeeper fan-out, targets accept only the Guardian, all-or-nothing against the real strategy, hook/vault flags leave the strategy untouched |
| Real strategy and vault (F4b) | the `_postE4` / `_postE5` tests in the same file, skipped until E4 and E5 merge |
