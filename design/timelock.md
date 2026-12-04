# Timelock (F2)

Status: **done; owner decisions of 2026-12-03 applied** (§2). The timelock is `src/CuratedTimelock.sol`
(OpenZeppelin `TimelockController` with its delay bounded to [48 h, 14 d] and no admin but itself). Roles and the
handover: `design/roles.md`. Tests: `test/unit/CuratedTimelock.t.sol`, `test/unit/Timelock.t.sol`,
`test/fuzz/Bounds.fuzz.t.sol`, `test/invariant/Governance.invariant.t.sol`; helpers `test/utils/TimelockOps.sol`,
`test/utils/GovernanceFixtures.sol`.

## 1. Model

- One `TimelockController` is the only `DEFAULT_ADMIN_ROLE` holder on every contract (RoleMatrix
  `assertSoleAdmin`). Every parameter change, every role grant or revoke on a target, and every change to the
  timelock itself (delay, its own roles) is an operation: **schedule (proposer) → wait `minDelay` → execute
  (executor)**. A canceller can cancel it while it is pending.
- The timelock is **self-administered from deployment**: `CuratedTimelock` passes `address(0)` as OZ's optional admin
  and takes the extra cancellers as a constructor argument, so no one but the timelock ever holds its
  `DEFAULT_ADMIN_ROLE`; its delay and roles change only through its own delayed operations.
- **Fast paths stay off the timelock** (F1): the guardian multisig clears monitor-set flags and revokes keepers through
  the Guardian contract without any delay; tightening is immediate (guardian or monitor). So the delay only has to
  protect LPs against parameter changes, multisig-set flag relaxes, exit-mode exits and role changes.

## 2. Values (owner, 2026-12-03)

| Item | Value | Where enforced |
|---|---|---|
| `minDelay` | **48 h**, bounded to **[48 h, 14 d]** | `CuratedTimelock` constructor and `updateDelay` (`CuratedTimelock__DelayOutOfBounds`) |
| proposers | the **governance multisig** (signers and threshold separate from the guardian multisig) | constructor `proposers` |
| executors | the **governance multisig only** (execution not open: no `address(0)` executor) | constructor `executors` |
| cancellers | the **governance multisig** (OZ: every proposer) + the **guardian multisig** (veto) | constructor `proposers`, `cancellers` |
| timelock admin | **none** (`address(0)`): self-administered | `CuratedTimelock` constructor |

Rules that go with the values:

1. **Delay vs the withdrawal queue.** Invariant: `minDelay ≥ maxQueueDelay + 24 h` at every allowed setting. It holds
   because `minDelay ≥ 48 h` (here) and **`maxQueueDelay ≤ 24 h` is a fixed bound in the vault's setter** (lane E,
   E5 acceptance; no cross-contract read). So an LP whose withdrawal is queued when a change is scheduled is paid
   before the change lands, with a day to spare.
2. **Guardian veto (T29).** The guardian multisig can cancel any pending operation, including one that would remove
   its canceller role, so it can block governance indefinitely. Accepted by the owner: liveness only (no funds at
   risk; withdrawals stay open, §3 of `design/roles.md`); recovery is redeployment.
   Test: `test_guardianMultisig_canCancel_cannotScheduleOrExecute`.
3. **No revoke-only signer path in v1.** Rotating an oracle signer is a timelock operation and waits 48 h. Residual
   risk: one compromised signer cannot move the price alone (majority quorum, 2-of-3 tolerates one bad signer; the
   oracle's change bound and freshness rules still apply); during the 48 h the guardian flags (surcharge off,
   fallback) cover the gap. Two compromised signers of three exceed that bound: the guardian flags are then the only
   on-chain response until the rotation lands (T2).
4. Emergency actions never wait for the delay (§1): tightening (guardian or monitor), the multisig's clearing of
   monitor-set flags and its keeper revocation all go through the Guardian contract.

## 3. Bypass analysis

Every way a parameter or a role could change, and what stops it. "Test" names are in `test/unit/Timelock.t.sol`
unless noted.

| Route | Stopped by | Test |
|---|---|---|
| Call a setter directly (anyone but the timelock: multisigs, Guardian contract, monitor, keeper, signer, reporter, deployer, strategy) | `onlyRole(DEFAULT_ADMIN_ROLE)` on every setter; the timelock is the only admin | `testFuzz_directSetters_rejectEveryoneButTimelock`, `test_directSetters_rejectNamedActors`; Roles.t.sol |
| Execute before the delay | OZ `isOperationReady` | `testFuzz_execute_beforeReady_reverts` |
| Schedule with a shorter delay | OZ `TimelockInsufficientDelay` | `testFuzz_schedule_belowMinDelay_reverts` |
| Schedule without PROPOSER_ROLE (incl. the guardian multisig, the Guardian contract) | `onlyRole(PROPOSER_ROLE)` | `testFuzz_schedule_nonProposer_reverts`, `test_cancellerOnly_cannotScheduleOrExecute`, `test_guardianContract_cannotScheduleOnTimelock` |
| Execute without EXECUTOR_ROLE | `onlyRoleOrOpenRole(EXECUTOR_ROLE)`; executor role not open | `testFuzz_execute_nonExecutor_reverts`, `test_setup_timelockRoleHolders` |
| Execute a cancelled op / replay a done op | OZ operation state | `test_cancelled_cannotExecute`, `test_executed_cannotReplay`, `test_done_cannotCancel` |
| Cancel without CANCELLER_ROLE (to block governance) | `onlyRole(CANCELLER_ROLE)` | `testFuzz_cancel_nonCanceller_reverts` |
| Shorten the delay directly | `updateDelay` only callable by the timelock itself | `testFuzz_updateDelay_direct_reverts` |
| Shorten the delay through an op | waits the current delay, and `CuratedTimelock` keeps it in [48 h, 14 d] | `test_updateDelay_onlyThroughOwnOp`; CuratedTimelock.t.sol `test_updateDelay_justBelowMin_reverts`, `test_updateDelay_justAboveMax_reverts`, `testFuzz_updateDelay_bounds` |
| Deploy with a short delay | constructor bound | CuratedTimelock.t.sol `test_constructor_justBelowMin_reverts`, `testFuzz_constructor_bounds` |
| Grant/revoke a role on the timelock outside an op | self-administered from deployment (no optional admin) | `testFuzz_timelockRoles_onlyThroughOwnOp`, `test_setup_timelockSelfAdministered`, CuratedTimelock.t.sol `test_roles_selfAdministeredWithCancellers` |
| Guardian multisig vetoes (T29) | accepted, liveness only; it cannot schedule or execute | `test_guardianMultisig_canCancel_cannotScheduleOrExecute`, invariant `invariant_guardianMultisigCancelOnly` |
| Any interleaving of the routes above by any actor | invariants: parameters equal the last executed op; no non-admin direct success; no early, unauthorized execution; delay in bounds; admin only the timelock (or a grant that went through the delay) | `test/invariant/Governance.invariant.t.sol` |
| Proposer grants itself or a stranger EXECUTOR / a second admin on a target | the grant is itself a delayed op, visible for the whole delay; RoleMatrix and the monitor (G4) see the RoleGranted | `test_proposer_cannotSelfEscalateFaster`, `test_roleGrantOnTarget_isDelayed`, `test_regression_delayedAdminGrant_thenDirectCall_20261203` |
| Executed op with an out-of-range value | every setter checks its bounds; the admin gets no wider range; the op reverts and changes nothing | `test/fuzz/Bounds.fuzz.t.sol` (`testFuzz_boundsEnforced_*`) |
| Batch hides one bad call among good ones | the batch reverts atomically; nothing applied | `test_batch_oneOutOfRange_revertsAtomically` |
| Guardian levers used to raise risk | hook (D5, H-a): the Guardian contract tightens and relaxes; it relaxes only by its provenance rules (F1/F3); GUARDIAN_ROLE is held by the Guardian contract alone | Roles.t.sol `test_hook_guardianTightens`, `test_hook_guardianRelaxes_postD5`, `testFuzz_hook_guardianMultiplier_postD5`, `testFuzz_hook_riskLevers_rejectOthers`; Guardian.hook.t.sol; F3 tests |
| One-time setup calls repeated after handover | `registerStrategyManager` once; `bind` once | Roles.t.sol `test_onceOnlyAdminCalls` |
| **Pointer setters with any non-zero address** (`CuratedHook.setOracle`, `setTrigger`, `setRiskEngine`) | **only the delay** (no interface/sanity check). Fail-open SafeCall bounds a bad callee's effect on swaps (base fee), but a malicious oracle/trigger can still price every swap within the fee clamp, and a malicious RiskEngine sees every swap | flagged for the owner / lane D (not changed in F2) |

## 4. Setter coverage (on main at `dbbeba1`)

| Contract | Setter | Bound in code | Covered by `testFuzz_boundsEnforced_*` |
|---|---|---|---|
| PriceOracle | `setQuorum` | M/2 < q ≤ M | yes |
| | `setMaxChangeBps` | [10, 10 000] | yes |
| | `setMaxFutureDrift` | [0, 5] s | yes |
| | `setMaxUpdateAge` | [10, 300] s | yes |
| | `setRecoveryRateBps` | [1, 100] | yes |
| | signer grant / revoke / renounce | keeps 2·q > M and q ≤ M | Roles.t.sol (`test_oracle_*`) |
| TimeWindowTrigger | `setWindow` / `setMoveBps` / `setMultiplier` | {1,2,5,12} / [1, 50] / [1e18, 2e18] | yes |
| GapTrigger | `setDelta` / `setMultiplier` | [−1 000, 2 000] / [1e18, 2e18] | yes |
| CounterMoveDiscount | `setWindow` / `setMoveBps` / `setDiscount` | {1,2,5,12} / [1, 50] / [0.8e18, 1e18] | yes |
| | `setEnabled` | bool | access only (Timelock.t.sol) |
| CompositeTrigger | `setTimeWindowRule` / `setGapRule` / `setCounterMoveRule` | as the single triggers, checked in source order | yes |
| RiskEngine | `setHedgeBand` | [0.5e18, 1e18] | yes |
| | `setOracleAlertAge` | 0 < a < hook `maxOracleAge` | yes |
| CuratedHook | `setMaxMultiplier` (timelock) | [1e18, 2e18] | yes |
| | `setConfig` | baseFee == deployed (immutable, D5); minFee ≤ baseFee ≤ maxFee ≤ 1e6; k ∈ [1e18, 2e18]; alertAge < maxOracleAge | yes (`testFuzz_boundsEnforced_hook_setConfig`, `test_regression_setConfig_baseFeeImmutable_20261203`) |
| | `setConfig` gas caps (each in [1, 2^24), integrator margin ≤ 120k), `maxOracleAge` ≤ 900 s, `maxPoolOracleDeviationBps` ≤ 10,000 | D5 | yes (F2b: `testFuzz_boundsEnforced_hook_setConfig_gasCaps`, `_maxOracleAge`, `_deviation`) |
| | `setOracle` / `setTrigger` / `setRiskEngine` | non-zero only | access only (§3 last row) |
| StrategyManager, CuratedVault, HedgeReporter | all setters (incl. **`maxQueueDelay` ≤ 24 h**, §2 rule 1) | E, not built | E reuses `TimelockOps` + the `_check` pattern |
| CuratedTimelock | `updateDelay` | [48 h, 14 d] | yes (CuratedTimelock.t.sol, both edges and just beyond) |
| Guardian | relax functions, `setReducedMultiplier` | F3/F4, not built | F3 |

## 5. For later lanes

- Put every parameter change in tests through `TimelockOps.tlRun` (or `tlSchedule` + `tlExecute`), not a prank of
  the admin, so the delay is part of the test; `tlRunExpectRevert` for out-of-range values.
- New bounded setters get a `testFuzz_boundsEnforced_<contract>_<setter>` in the same shape (valid → applied and Done;
  invalid → exact error, unchanged, op stays Ready).
- I2's deploy script: deploy `CuratedTimelock(48 h, [gov], [gov], [guardianMultisig])`, hand over every contract,
  then run the RoleMatrix checks on every contract **and** the timelock (sole admin = itself, no deployer role).
