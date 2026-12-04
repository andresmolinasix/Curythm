# F2b — post-D5 follow-up (F1/F2/F3 skips removed, D5 bounds fuzz)

## Changelog

- F2b: un-skipped the five post-D5 tests (Roles.t.sol `test_hook_guardianRelaxes_postD5`,
  `testFuzz_hook_guardianMultiplier_postD5`; Guardian.hook.t.sol `test_hook_relax_postD5`,
  `test_hook_timelockRelaxThroughGuardian_postD5`; Bounds.fuzz.t.sol
  `test_regression_setConfig_baseFeeImmutable_20261203`); added timelocked bounds fuzz for D5's hook config bounds
  (`testFuzz_boundsEnforced_hook_setConfig_gasCaps`, `_maxOracleAge`, `_deviation`); design/timelock.md §4 rows
  updated.

## Report

```
Task: F2b | Branch: lane-F/F2b-postD5 | Commit: (the commit adding this file)
Done: 5 post-D5 tests un-skipped, all pass against D5 unchanged (no assertion edits needed); NatSpec "SKIPPED until
      D5" notes replaced. 3 new testFuzz_boundsEnforced_hook_setConfig_* through the timelock (schedule → 48 h →
      execute; invalid ops revert ParameterOutOfBounds and stay Ready), one D5 bound each, the rest held valid:
      maxOracleAge ≤ 900 with alertAge < maxAge; maxPoolOracleDeviationBps ≤ 10,000; each gas cap in [1, 2^24) and
      integratorMargin ≤ 120k. design/timelock.md §4: hook rows now point at the tests.
Tests: forge test 756 passed, 0 failed, 18 skipped (was 20 skipped + 5 post-D5 on main); fmt clean. No src/ change.
Deviations from BACKLOG: none.
Questions / blockers: none.
Network access: git fetch from origin only.
```
