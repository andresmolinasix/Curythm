# Role matrix (F1)

Status: F1, owner decisions of 2026-12-03 (relayed by the integrator). Role ids: `src/interfaces/Roles.sol` (frozen).
Access control: **plain OpenZeppelin `AccessControl`** on every contract (`AccessControlEnumerable` on the oracle,
for the signer count). No `AccessControlDefaultAdminRules`; no lane F change to lanes A–D code (the hook's guardian
relax branch is lane D's, in D5). Tests: `test/unit/Roles.t.sol`, helper `test/utils/RoleMatrix.sol`. Interface
change (approved 2026-12-03, re-tag after the merge): `design/changes/F1.md` (guardian relax provenance and `setBy`,
`enterExit` multisig-only, revoke-only keeper revocation).

## 1. Holders

| Role | Holder(s) in production | Held on | Admin of the role |
|---|---|---|---|
| `DEFAULT_ADMIN_ROLE` (0x00) | **The `CuratedTimelock` only** (exactly one holder after S1; the deployer renounces) | every contract | itself (0x00) |
| `GUARDIAN_ROLE` | **The Guardian contract (`IGuardian`) only** on the hook, StrategyManager and vault. On the Guardian contract itself: the guardian multisig | hook, strategy, vault; Guardian | 0x00 |
| `MONITOR_ROLE` | The off-chain monitor bot (G4) | Guardian | 0x00 |
| `KEEPER_ROLE` | Range keeper, hedge keeper, regime keeper: **one address each** (owner, 2026-12-03); several allowed (T7) | strategy, vault | 0x00 (see §4 for immediate revocation) |
| `ORACLE_SIGNER_ROLE` | The N-of-M updater signing keys (relay is permissionless) | oracle | 0x00 |
| `HEDGE_REPORTER_ROLE` | The hedge keeper's report-signing key (relay is permissionless) | hedge reporter | 0x00 |

Contract-to-contract bindings (fixed addresses, not roles):

| Binding | Set by | Where |
|---|---|---|
| hook → `RiskEngine.recordSwap` | `RiskEngine.bind` (admin, once) | `RiskEngine__NotHook` |
| StrategyManager → `RiskEngine.setPosition` | `RiskEngine.bind` | `RiskEngine__NotStrategyManager` |
| hedge reporter → `RiskEngine.setHedgePosition` | `RiskEngine.bind` | `RiskEngine__NotHedgeReporter` |
| StrategyManager → hook add/remove liquidity | `CuratedHook.registerStrategyManager` (admin, once) | liquidity gate (D2) |
| vault → `StrategyManager.onDeposit` / `payWithdrawal` | `StrategyManager.bindVault` (admin, once; E1) | "only the vault" |

No role id is ever shared between a human key and a contract on the same target: on the hook, strategy and vault the
guardian is a contract; the multisig and monitor act **only** through it, so every tighten updates the flag and the
target in one transaction (T21).

## 2. Function matrix

`A` = `DEFAULT_ADMIN_ROLE` (timelock). `G` = `GUARDIAN_ROLE`. `M` = `MONITOR_ROLE`. `K` = `KEEPER_ROLE`.
Built = covered by `test/unit/Roles.t.sol` against the real contract; Interface = specified by the frozen interface,
implemented by the named lane (its tests must use `RoleMatrix`).

### CuratedHook (D, built)

| Function | Who | Rule |
|---|---|---|
| `registerStrategyManager` | A | once, before init |
| `setOracle`, `setTrigger`, `setRiskEngine`, `setConfig` | A | bounds in code (D5) |
| `setMaxMultiplier` | A: any in [1e18, 2e18]; G: only ≤ current **until D5**; after D5 (H-a, approved) any in [1e18, 2e18] (the Guardian contract enforces provenance) | `CuratedHook__NotRiskReducing` until D5 |
| `setSurchargePaused` | A: both; G: `true` only **until D5**; after D5 both (relax only through the Guardian's provenance rules) | `CuratedHook__NotRiskReducing` until D5 |
| `beforeInitialize` (via PoolManager) | A (sender) | one pool, full key match (T25) |
| `grantRole` / `revokeRole` (any role) | A | — |

### PriceOracle (A, built)

| Function | Who | Rule |
|---|---|---|
| `update` | anyone (relay) | ≥ `quorum` signatures from distinct `ORACLE_SIGNER_ROLE` holders |
| `setQuorum` | A | M/2 < q ≤ M |
| `setMaxChangeBps`, `setMaxFutureDrift`, `setMaxUpdateAge`, `setRecoveryRateBps` | A | bounds in code |
| `grantRole(ORACLE_SIGNER_ROLE)` | A | keeps 2·q > M (raise q first) |
| `revokeRole` / `renounceRole(ORACLE_SIGNER_ROLE)` | A / the signer | keeps q ≤ M (lower q first) |

### Triggers (B, built): TimeWindowTrigger, GapTrigger, CounterMoveDiscount, CompositeTrigger

| Function | Who |
|---|---|
| `multiplier` (view) | anyone |
| TimeWindow `setWindow`, `setMoveBps`, `setMultiplier`; Gap `setDelta`, `setMultiplier`; CounterMove `setEnabled`, `setWindow`, `setMoveBps`, `setDiscount`; Composite `setTimeWindowRule`, `setGapRule`, `setCounterMoveRule` | A |

### RiskEngine (C, built)

| Function | Who |
|---|---|
| `bind` | A, once (deployer during S1) |
| `setHedgeBand`, `setOracleAlertAge` | A |
| `recordSwap` / `setPosition` / `setHedgePosition` | bound hook / strategy / reporter |

### StrategyManager (E, interface)

| Function | Who | Rule |
|---|---|---|
| `recentre`, `reducePosition`, `pull`, `restore`, `sendMarginToVenue`, `returnMarginFromVenue` | K | slippage/deadline bounds; `restore` blocked in exit mode; margin ≤ `maxMarginTransferUsdc`, only to the timelock-set venue; **minimum interval between re-centres and between pulls, timelock-settable and bounded (owner, 2026-12-03; E acceptance)** |
| `pokeEdge` | anyone | state only |
| `onDeposit`, `payWithdrawal` | the vault | — |
| `bindVault(vault)` (E1, approved 2026-12-03) | A, **once** (deployer during S1) | binds the vault; a second call reverts; zero address reverts |
| `setFallbackActive(true)`, `setExitMode(true)` | G (the Guardian contract) | tighten |
| `setFallbackActive(false)` | A; G (the Guardian contract, which enforces provenance, F3) | relax |
| `setExitMode(false)` | A; G (the Guardian's `leaveExit` is itself timelock-only) | relax |
| `setVenueDepositAddress`, `setMaxMarginTransfer`, `setRangeConfig`, `setSwapAdapter`, `setLendingAdapter` | A | bounds in code |
| `revokeKeeper(keeper)` (approved, `design/changes/F1.md` §3) | G (the Guardian contract) | revokes `KEEPER_ROLE` only; never grants |

### CuratedVault (E, interface)

| Function | Who | Rule |
|---|---|---|
| `deposit`/`mint`, `withdraw`/`redeem` (buffer), `requestRedeem`, `claim` | anyone | deposits blocked while `depositsPaused` |
| `processQueue` | K, or anyone while the head is overdue | `CuratedVault__NotKeeperAndNotOverdue` |
| `setDepositsPaused(true)` | G (the Guardian contract) | tighten |
| `setDepositsPaused(false)` | A; G (the Guardian contract, which enforces provenance, F3) | relax |
| `setDepositCap`, `setBufferTargetBps`, `setMaxQueueDelay` | A | bounds in code |
| `revokeKeeper(keeper)` (approved, `design/changes/F1.md` §3) | G (the Guardian contract) | revokes `KEEPER_ROLE` only; never grants |

### HedgeReporter (E, interface)

| Function | Who |
|---|---|
| `report` | anyone (relay); signature from a `HEDGE_REPORTER_ROLE` key, bounded |
| `setBounds` | A |

### Guardian (F3, built: `src/Guardian.sol`)

| Function | Who | Applies to |
|---|---|---|
| `tightenSurcharge(REDUCED)` | G (multisig) or M (monitor) | saves the hook cap; hook `setMaxMultiplier(min(reducedMultiplierWad, cap))` |
| `tightenSurcharge(OFF)` | G or M | hook `setSurchargePaused(true)` (from NORMAL: both steps, both recorded) |
| `activateFallback` | G or M | strategy `setFallbackActive(true)` |
| `pauseDeposits` | G or M | vault `setDepositsPaused(true)` |
| `enterExit` | **G (multisig) only, never M** (owner, 2026-12-03: the "withdrawal pause" of the decision is exit mode; withdrawals stay open in exit mode, ARCHITECTURE §11) | strategy `setExitMode(true)` + vault `setDepositsPaused(true)` if not already paused (then provenance MULTISIG; else unchanged) |
| `relaxSurcharge`, `deactivateFallback`, `unpauseDeposits` | A always; **G (multisig) when every step being cleared was set by M** (§3) | the inverse target call; relax to NORMAL restores the saved hook cap only if the hook cap still equals what the Guardian applied (`MaxMultiplierRestored`), else keeps the timelock's value (`MaxMultiplierRestoreSkipped`) (owner, F3 Q1) |
| `unpauseDeposits` during exit mode | nobody: `Guardian__ExitModeActive()` (contract-local error, owner F3 Q3); leave exit first | — |
| `leaveExit` | A only | strategy `setExitMode(false)`; deposits stay paused |
| `setReducedMultiplier` | A; in [1e18, 2e18) | — ; applied at the next NORMAL → REDUCED step only (owner, F3 Q2); to lower k now the timelock calls `hook.setMaxMultiplier` |
| `revokeKeeper(keeper, reason)` (approved, `design/changes/F1.md` §3) | G (multisig) only, never M | strategy + vault `revokeKeeper(keeper)` |

## 3. Tighten and relax (owner, 2026-12-03)

1. Every tighten goes through one of the four flags of the Guardian contract; the flag and its target change in the
   same transaction (T21).
2. **Provenance.** The Guardian records who set each flag (each surcharge step separately): monitor or multisig.
3. **Relax.**
   - A flag (or surcharge step) set by the **monitor** may be cleared by the **multisig** at once, without the timelock.
   - A flag set by the **multisig** needs the **timelock** to clear.
   - The **monitor never relaxes** anything.
   - The timelock may always clear anything.
4. **Exit mode** (the decision's "withdrawal pause"; owner, 2026-12-03): only the multisig may enter it; the monitor
   may set `surchargeMode`, `fallbackActive` and `depositsPaused` only. Withdrawals stay open in exit mode. Since only
   the multisig sets `exitMode`, leaving it always needs the timelock.
5. **Re-assertion: no special case.** Tightening an already-set flag reverts `Guardian__AlreadySet` for everyone;
   provenance never changes on a re-assertion, so the multisig cannot "lock" a monitor-set flag.
6. Approved 2026-12-03 as `design/changes/F1.md` (IGuardian NatSpec + `setBy(uint8)` view; targets accept relaxing
   from the Guardian contract; hook branch H-a lands in D5). Implementation: F3/F4, E, D5.

Tests F3/F4 must have (names expected):

| Test | Checks |
|---|---|
| `test_monitorSetFlag_multisigClears` | for each flag: M tightens, G relaxes, the target is relaxed in the same tx |
| `test_multisigSetFlag_multisigCannotClear` | for each flag: G tightens, G's relax reverts; A's relax succeeds |
| `test_monitorCannotRelax` | every relax function reverts for M |
| `test_monitorCannotEnterExit` | `enterExit` reverts for M; no flag or target changes |
| `test_surchargeSteps_provenancePerStep` | M → REDUCED, G → OFF: G cannot go below OFF→REDUCED; after A relaxes to REDUCED, G may clear to NORMAL |
| `test_reassertSetFlag_revertsAlreadySet_forEveryone` | monitor or multisig re-asserting a set flag reverts; `setBy` unchanged |
| `test_setBy_tracksProvenance`, `test_setBy_invalidFlag_reverts` | `setBy` per flag id; `Guardian__InvalidFlag` |
| `test_eachFlag_appliesOnlyItsAction`, `test_flagsIndependent` | T21 (existing names) |
| `testFuzz_multisigCannotGrantKeeper_anyRoute` | §4: the multisig (directly and through every Guardian function) never adds a `KEEPER_ROLE` holder on strategy or vault (RoleMatrix replay) |
| `test_revokeKeeper_multisig_revokesOnStrategyAndVault`, `test_revokeKeeper_monitor_reverts` | §4; full list in `design/changes/F1.md` §3.4 |

### Withdrawals are never paused (owner, 2026-12-03)

"Exit mode" in the decision's wording was a "withdrawal pause"; it is **not** one. Exit mode pulls liquidity, blocks
`restore` and pauses **deposits**; withdrawals stay open (ARCHITECTURE §11). **No role can pause withdrawals**: there
is no withdrawal flag in any interface, and no role-gated function blocks `withdraw` / `redeem` / `requestRedeem` /
`claim`. Their only reverts are automatic price-safety checks that no role call triggers:

- the strategy's NAV guard (ICuratedVault, IStrategyManager `nav`): stale oracle (NAV staleness = `maxOracleAge`,
  360 s) or pool/oracle deviation beyond the bound;
- a held update (the oracle rejects a jump beyond `maxChangeBps` until the recovery path allows it, A1), which shows
  up as one of the two above;
- a stale hedge report (`maxReportAge`; T7 `test_staleHedgeReport_blocksNav`);
- plus the ordinary ERC-4626 limits (buffer size → the request goes to the FIFO queue, which a keeper processes or,
  once the head is overdue, anyone).

Residual (for the threat model, not a role call): oracle signers or the hedge reporter key that **stop signing** make
the oracle or the report stale and so stall withdrawals (`maxWithdraw` is 0 while the NAV guard trips) until updates
resume (T1/T7 liveness); the timelock can change the oracle and its bounds, within code
bounds and only after its delay.

## 4. Keepers (owner, 2026-12-03)

- **One `KEEPER_ROLE` for v1: accepted trade-off.** A compromised range keeper could also call the hedge keeper's
  functions and vice versa. Bounds that hold whatever the key: slippage and deadlines on every keeper swap; margin only
  to the timelock-set venue address and ≤ `maxMarginTransferUsdc` per call; `restore` blocked in exit mode, `pull`
  only while `fallbackActive`; a minimum interval between re-centres and between pulls (E); NAV bounded by the oracle
  and signed reports. Liveness: several keepers may hold the role, and an overdue queue head opens `processQueue` to
  anyone (T7).
- **One address per keeper job** (range, hedge, regime). The monitor (G4) alerts when an address acts outside its job
  (e.g. the hedge keeper's address calls `recentre`).
- **Immediate revocation by the multisig: revoke only, never grant** (owner, 2026-12-03). The guardian multisig can
  revoke a keeper address without the timelock delay; granting `KEEPER_ROLE` stays with the timelock, and no route
  lets the multisig (or the Guardian contract) grant it. **Plain `AccessControl` cannot express it today:** the admin
  of `KEEPER_ROLE` is `DEFAULT_ADMIN_ROLE` = the timelock, the multisig holds no role on the strategy or vault, and
  making GUARDIAN_ROLE the role admin would also let it grant. Approved (`design/changes/F1.md` §3, R-a, 2026-12-03): `IGuardian.revokeKeeper(keeper, reason)` (GUARDIAN_ROLE on the Guardian only,
  not the monitor) calls `revokeKeeper(keeper)` on the strategy and the vault, which only the Guardian contract
  (GUARDIAN_ROLE) may call and which can only revoke `KEEPER_ROLE`. `getRoleAdmin(KEEPER_ROLE)` stays 0x00.
  F3 built the Guardian side (`Guardian.revokeKeeper`); until E builds the target side, revocation waits for the timelock delay (48 h); the stop-gap is the guardian flags
  (fallback / exit) and the keeper bounds above.

| Path | Revoke KEEPER_ROLE | Grant KEEPER_ROLE |
|---|---|---|
| Timelock: `revokeRole` / `grantRole` on strategy, vault | yes (after the delay) | yes (after the delay) |
| Multisig → `Guardian.revokeKeeper` → strategy/vault `revokeKeeper` | yes, at once | **no route** |
| Monitor | no | no |
| Guardian contract calling `grantRole` on a target | — | reverts (`AccessControlUnauthorizedAccount(guardian, 0x00)`) |

## 5. Monitoring of roles (owner, 2026-12-03)

The monitor (G4) watches `RoleGranted` / `RoleRevoked` on every contract and alerts on any change to
`DEFAULT_ADMIN_ROLE`, `GUARDIAN_ROLE` or `KEEPER_ROLE`. Plain `AccessControl` is not enumerable, so these events are
also the only complete record of holders: `RoleMatrix.holdersFromLogs` rebuilds the holder set from them, and the
same replay is what G4 and the I2 script run off-chain.

## 6. Setup and handover (S1)

Order, in one script (I2, `script/Deploy.s.sol`), aborting before step 6 if any check fails:

1. Deploy every contract with `admin = deployer`.
2. Initialize the pool (hook `beforeInitialize`: admin only).
3. `RiskEngine.bind(hook, strategy, reporter)`; `StrategyManager.bindVault(vault)` (once); read the bound addresses back.
4. Grant: `GUARDIAN_ROLE` on hook/strategy/vault → the Guardian contract; on the Guardian → the multisig;
   `MONITOR_ROLE` on the Guardian → the monitor; `KEEPER_ROLE` on strategy/vault → one address per keeper job;
   `ORACLE_SIGNER_ROLE` → the signers (constructor); `HEDGE_REPORTER_ROLE` → the reporter key.
5. Grant `DEFAULT_ADMIN_ROLE` to the timelock on every contract.
6. Deployer `renounceRole(DEFAULT_ADMIN_ROLE)` on every contract.
7. Assert on every contract (the `RoleMatrix` checks, also in I1/I2):
   - `DEFAULT_ADMIN_ROLE` holders == {timelock} (`assertSoleAdmin`);
   - `GUARDIAN_ROLE` holders on hook/strategy/vault == {Guardian contract}, which has code; no EOA holds it
     (`assertGuardianIsContractOnly`);
   - `getRoleAdmin(r) == 0x00` for every role id (`assertRoleAdminsDefault`);
   - the deployer holds no role.

## 7. Timelock (owner, 2026-12-03; F2, `design/timelock.md`)

| Timelock role | Holder |
|---|---|
| `DEFAULT_ADMIN_ROLE` on the timelock | the timelock itself only (`CuratedTimelock` takes no optional admin) |
| `PROPOSER_ROLE` | the governance multisig (signers and threshold separate from the guardian multisig) |
| `EXECUTOR_ROLE` | the governance multisig only (execution not open) |
| `CANCELLER_ROLE` | the governance multisig + the guardian multisig (veto) |

1. **Delay:** `minDelay` 48 h, bounded in code to [48 h, 14 d] (`CuratedTimelock`, constructor and `updateDelay`).
   With **`maxQueueDelay` ≤ 24 h** (a fixed bound in the vault, lane E5), `minDelay ≥ maxQueueDelay + 24 h` at every
   allowed setting.
2. **Guardian veto (T29):** the guardian multisig can cancel any pending operation, including the one that would
   remove its veto. Liveness only (no funds at risk, withdrawals stay open); recovery is redeployment. It can never
   schedule or execute (`test_guardianMultisig_canCancel_cannotScheduleOrExecute`).
3. **No revoke-only oracle-signer path in v1:** signer rotation waits 48 h; the majority quorum (2-of-3) tolerates one
   bad signer and the guardian flags cover the gap (T2).
4. Fast paths stay off the timelock (§3, §4): tightening, the multisig's clearing of monitor-set flags and its keeper
   revocation go through the Guardian contract; only parameter changes, multisig-set flags, leaving exit and role
   changes wait for the delay.
