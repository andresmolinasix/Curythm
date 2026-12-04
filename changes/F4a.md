# F4a — Guardian against the real targets on main; Route v1 §5 trigger table

## Changelog

- F4a: `test/integration/GuardianRealTargets.t.sol`, the Guardian over the real CuratedHook and the real
  StrategyManager (E1), with the vault mocked until E5: revokeKeeper fan-out revokes KEEPER_ROLE only on the real
  strategy; only the Guardian may call it; the Guardian can't grant (fuzz over every Guardian route); all-or-nothing
  against the real strategy, valid before and after E4; hook and vault flags leave the strategy untouched. The F4b
  tests (`_postE4`, `_postE5`) are written and skipped. `design/guardian.md`: the trigger table (metric → threshold →
  flag → caller → target effect → relax), the non-flag actions, the relax rules and the T21 test map.

## Split (agreed with the integrator, 2026-12-04)

- **F4a (this task):** everything that runs on main today, plus the trigger table.
- **F4b (after E4 and E5 merge):** swap MockCuratedVault for E5's CuratedVault in the fixture and remove the skips from
  test_realStrategy_fallback_relaxByProvenance_postE4, test_realStrategy_exit_pullsAndBlocksRestore_postE4,
  test_realStrategy_acceptsOnlyGuardian_levers_postE4, test_realTargets_eachFlag_appliesOnlyItsAction_postE5,
  test_realTargets_flagsIndependent_postE5, test_realVault_pauseDeposits_withdrawalsOpen_postE5 and
  test_realVault_acceptsOnlyGuardian_postE5. Then retire RoleCheckingTarget (test/utils/GuardianFixtures.sol) from
  the keeper tests.

## Report

```
Task: F4a | Branch: lane-F/F4-guardian-e2e | Commit: (the commit adding this file)
Done: test/integration/GuardianRealTargets.t.sol: 9 live tests (1 fuzz) and 7 skipped F4b tests.
      design/guardian.md: trigger table using only the public thresholds (IGuardian NatSpec, ARCHITECTURE §11/§12);
      nothing copied from research/. The 90-day exit trigger is a monitor alert to the multisig (owner/integrator,
      2026-12-04).
Tests: forge test 844 passed, 0 failed, 25 skipped (7 of them the F4b tests); fmt clean; no src/ change.
Deviations from BACKLOG: F4 split into F4a/F4b (approved); the integrator adds the F4b note to the BACKLOG row.
Questions / blockers: F4b is blocked on E4 (strategy setFallbackActive/setExitMode/pull/restore) and E5 (vault).
Network access: git fetch from origin only.
```
