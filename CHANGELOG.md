# Changelog

## Unreleased

### E2 — RangePolicy method A (re-centre)
- **State refactor (design/changes/E2-size.md, option A), no behaviour change.**
  - All StrategyManager mutable state (vault, position, range config, idle ETH, idle USDC) moves into one `StrategyState` struct (`src/libraries/StrategyState.sol`, append-only), so feature libraries can take it as `StrategyState storage` and run by DELEGATECALL against a layout the compiler checks.
  - Runtime size is unchanged (15,381 B).
  - New size budget test `test_gas_size_strategyManagerRuntimeWithinBudget`: runtime ≤ 23,500 B, under EIP-170 (24,576 B). It uses the `test_gas` prefix so the unoptimized coverage run skips it.
- **RangePolicy, Method A** (`src/StrategyManager.sol` + external libraries `src/libraries/RecentreLib.sol`, `src/libraries/StrategyMath.sol`, linked):
  - `recentre(params)`: KEEPER_ROLE, `nonReentrant`.
    - Checks, in order: deadline (T5); minimum interval (`StrategyManager__RecentreTooSoon(nextAllowed)`); `shouldRecentre()` (`RecentreNotNeeded`); Method A (Method B reverts `NotImplemented`, E2 scope is A).
    - Removes all liquidity.
    - Swaps only the removed capital (principal + collected fees) to the value split of `targetRange()` at the oracle price, through `swapAdapter`. Output is measured by balance difference, min out = max(`params.minAmountOut`, oracle value × (1 − `maxSlippageBps`)), and the USDC approval is reset to 0.
    - In ONE unlock: reprices the empty pool to the signed oracle sqrtPrice (zero-liquidity price-limit swap, exact input 1 wei, no value moved), adds the largest L at `targetRange()`, then re-checks the pool-vs-oracle guard.
    - The idle buffer is never used. Emits `Recentred` then `HedgeIntentRaised` every time, and clears the edge-dwell timer.
  - **Owner decision (2026-12-04, option (a), relayed by the integrator):**
    - Reprice the empty pool to the signed oracle sqrtPrice inside the strategy's own unlock, then re-add centred.
    - Constraints: the position is empty, keeper path only, the oracle is fresh and not held.
    - ARCHITECTURE §7 is read as "no value-moving rebalance swap in our own pool": Method A's imbalance swap still goes to the external venue.
    - T25 (design/threat_model.md, updated here): the guard checks that the add target is the signed oracle price.
    - E4 `restore` and E7 `deployIdle` use the same mechanism.
  - `shouldRecentre()` uses the oracle price. Reason 1: out of band. Reason 2: in the edge zone (within `edgeBufferBps` of an edge) with the dwell timer started ≥ `edgeDwell` ago; immediately when `edgeDwell` = 0. No position → (false, 0).
  - `pokeEdge()` (permissionless, state only): starts the timer in the edge zone or out of band (`EdgeDwellStarted`), clears it in the interior (`EdgeDwellCleared`).
  - `targetRange()`: the tightest tick-aligned band containing [P·(1 − widthBelow), P·(1 + widthAbove)] at the oracle price.
  - `setSwapAdapter` (timelock, code required, `SwapAdapterSet`).
  - Contract-local:
    - `setMinRecentreInterval` (timelock, [60 s, 1 h], default 5 min, `MinRecentreIntervalSet`);
    - views `minRecentreInterval()`, `lastRecentre()`, `edgeDwellSince()`;
    - errors `SwapAdapterNotSet`, `RecentreTooSoon`.
  - `receive()` also accepts ETH from the swap adapter.
- **RangeConfig bounds (provisional until I3; integrator ANSWER E2, 2026-12-04):** widths [100, 2000] bps (deploy default 461 / 433), `edgeBufferBps` ≤ half the narrower width, `edgeDwell` ≤ 1 h, `maxSlippageBps` [5, 200] (deploy default 50), deviation bound unchanged [50, 500]. The research backtest doesn't model edge dwell, so edge buffer and T_edge are not data-derived yet.
- **NAV math** (`positionValue`, `deviationBps`) moved to StrategyMath for size. `nav()` / `totalNav()` and their guards stay in StrategyManager. Trade-off: `totalNav()` costs +4.4k gas warm (89,158 → 93,572, ≈ 5 %) for 1.8 KB of contract size. That is a view-path cost, not a hook callback; kept (integrator ANSWER E2, 2026-12-04).
- **Reentrancy (integrator CHANGES E2, 2026-12-04; Slither):**
  - `unlockCallback` now books both idle balances from the net unlock deltas (`_bookIdle`, with the `InsufficientIdle*` checks) before any settle / take (`_settleOrTake`). No ETH or token leaves before the books are final. This fixes Slither reentrancy-eth (High).
  - `onDeposit` and `payWithdrawal` are `nonReentrant`, sharing the lock with `recentre`. Found while answering the CHANGES: a malicious swap adapter could deposit through the vault during `adapter.swap`. The deposit would be counted twice, once by `onDeposit` and once in the swap's balance difference, and it would also satisfy min out with no real output. Without the lock, `test_reentrancy_adapterDepositsThroughVault_reverts` showed idle USDC 500,000 USDC above the real balance.
- **Sizes:** StrategyManager 20,210 B, RecentreLib 7,175 B, StrategyMath 7,721 B (design/changes/E2-size.md, "Measured after E2").

### F4a — Guardian against the real targets, trigger table
- F4a: `test/integration/GuardianRealTargets.t.sol`, the Guardian over the real CuratedHook and the real
  StrategyManager (E1), with the vault mocked until E5: revokeKeeper fan-out revokes KEEPER_ROLE only on the real
  strategy; only the Guardian may call it; the Guardian can't grant (fuzz over every Guardian route); all-or-nothing
  against the real strategy, valid before and after E4; hook and vault flags leave the strategy untouched. The F4b
  tests (`_postE4`, `_postE5`) are written and skipped. `design/guardian.md`: the trigger table (metric → threshold →
  flag → caller → target effect → relax), the non-flag actions, the relax rules and the T21 test map.

### E1 — StrategyManager (positions, liquidity path, NAV guards)
- **E1 `StrategyManager`** (`src/StrategyManager.sol`): the hook's only liquidity sender. Adds and removes go through `poolManager.unlock` → `unlockCallback`, which accepts only the PoolManager and only for an unlock the strategy started (transient flag). One active range, fixed salt `POSITION_SALT`. Idle ETH and USDC are internal accounting: direct transfers are not counted, and `receive()` accepts ETH from the PoolManager only. Every change pushes `RiskEngine.setPosition(position, idleEth)` (the RiskEngine is read from the hook).
  - **NAV at the oracle price:** position principal comes from `LPMath.amountsRaw` at the oracle `sqrtPriceX96`, and ETH is valued at the oracle `price`, in USDC 1e6, rounded down. `hedgeEquity`, `marginInTransit` and `accruedCosts` are 0 until E6.
  - **Uncollected pool fees count live** (owner, 2026-12-03): they are in `positionValue`, computed exactly as v4 `Position.update` will pay them: (feeGrowthInside − feeGrowthInsideLast) × L / 2¹²⁸, from `StateLibrary.getFeeGrowthInside` and the position's stored `feeGrowthInside*LastX128`. This is a view with no state change, exposed as the contract-local `uncollectedFees()`. NAV doesn't jump when fees are collected. A `donate` to the pool (T26) raises NAV at once, for the holders at that moment.
  - The position is written before the PoolManager call in `_addLiquidity` / `_removeLiquidity` (effects before the interaction).
  - **`nav()` / `totalNav()` revert:**
    - `StrategyManager__OracleStale()` when the oracle price is invalid, older than the hook's `config().maxOracleAge` (one source, 360 s), or **held** (`heldSince() != 0`, A4);
    - `StrategyManager__PoolOracleDeviation(poolPrice, oraclePrice, bound)` when the deviation exceeds the bound;
    - fail-closed when the hook or oracle call fails.
  - **The pool-vs-oracle guard runs on every add** (T25, T6); removals are not guarded.
  - **Deviation bound** `RangeConfig.maxPoolOracleDeviationBps`: default 100 bps, timelock range [50, 500] (owner, 2026-12-03; provisional until I3).
  - `setRangeConfig` bounds: widths [50, 5000] bps; `edgeBufferBps` below both widths; `edgeDwell` ≤ 1 day; method A or B; `maxSlippageBps` [1, 500]. Widths, dwell and slippage are provisional until E2, which proposes final values from the backtest (owner, 2026-12-03).
  - One-shot admin `bindVault`: rejects address(0) and addresses without code.
  - `onDeposit` (the vault transfers first) and `payWithdrawal` are vault-only.
  - `revokeKeeper` is GUARDIAN_ROLE only and revoke-only.
  - Functions owned by E2–E7 revert `StrategyManager__NotImplemented()`.

### F2b — post-D5 follow-up (skips removed, D5 bounds fuzz)
- F2b: un-skipped the five post-D5 tests (Roles.t.sol `test_hook_guardianRelaxes_postD5`,
  `testFuzz_hook_guardianMultiplier_postD5`; Guardian.hook.t.sol `test_hook_relax_postD5`,
  `test_hook_timelockRelaxThroughGuardian_postD5`; Bounds.fuzz.t.sol
  `test_regression_setConfig_baseFeeImmutable_20261203`); added timelocked bounds fuzz for D5's hook config bounds
  (`testFuzz_boundsEnforced_hook_setConfig_gasCaps`, `_maxOracleAge`, `_deviation`); design/timelock.md §4 rows
  updated.

### D5 — hook setters, bounds, packed storage
- D5: CuratedHook storage packed (immutable baseFee and pool id; slots A/B/C, ≤ 3 cold slots per swap), setter bounds (baseFee fixed, oracleAlertAge < maxOracleAge ≤ 900 s, deviation ≤ 10,000 bps, gas caps in [1, 2^24), on-chain integrator margin ≤ 120,000), Guardian relax rule (F1 H-a), code required at oracle/trigger/RiskEngine, final default caps 10,800 / 10,200 / 56,100; hook-own gas 43,636 → 23,877 per swap.

### F3 — Guardian contract
- F3: `src/Guardian.sol` (IGuardian): four independent flags with per-step provenance (`setBy`), tighten by the
  multisig or the monitor (`enterExit` and `revokeKeeper` multisig only), relax by provenance (multisig clears
  monitor-set steps, timelock everything, monitor never), re-assertion reverts for everyone, all-or-nothing target
  calls (T21), saved hook cap restored on relax only if unchanged since the Guardian applied it
  (`MaxMultiplierRestored` / `MaxMultiplierRestoreSkipped`), `Guardian__ExitModeActive` for unpausing deposits during
  exit, `revokeKeeper` fan-out to strategy and vault (revoke only). design/roles.md: Guardian rows built,
  `StrategyManager.bindVault` (E1) added to the matrix, wiring table and S1 order.
- F3: Bounds fuzz pins the hook's baseFee (immutable in D5); D5 setConfig regression tests (`test_regression_setConfig_counterexample_20261203`, `test_regression_setConfig_baseFeeImmutable_20261203`, skipped until D5).

### H2 — Forge replay harness
- H2: Forge replay harness in `replay/forge/` (replay profile only). It replays H1 events against the real hooked pool: PriceOracle with 2-of-3 signed pushes, TimeWindowTrigger by default (CompositeTrigger with Gap off as an option, an opted-in δ labelled exploratory), RiskEngine and CuratedHook. The pool runs anchored (default) or free-running. It writes per-swap results and a run summary to `replay/out/results/<run>/`. Also: the exporter's `chunk` command, `replay/ci_replay.sh [latency]`, and the 2026-09-22 day fixture.

### F2 — timelock (src/CuratedTimelock.sol, design/timelock.md)
- **F2 timelock**:
  - `src/CuratedTimelock.sol`: OpenZeppelin `TimelockController`.
    - `minDelay` is bounded in code to [48 h, 14 d], in the constructor and in `updateDelay`
      (`CuratedTimelock__DelayOutOfBounds`; the caller check comes first).
    - It takes no optional admin (self-administered from deployment) and accepts explicit extra cancellers.
  - Owner values (2026-12-03), recorded in `design/timelock.md` §2 and `design/roles.md` §7:
    - delay 48 h;
    - proposer and executor: the governance multisig;
    - cancellers: the governance multisig and the guardian multisig (veto, T29);
    - invariant `minDelay ≥ maxQueueDelay + 24 h`, with `maxQueueDelay ≤ 24 h` enforced in the vault (E5);
    - no revoke-only oracle-signer path in v1.
  - `design/timelock.md`: a bypass analysis (every route to a parameter or role, what stops it, and which test shows
    it) and setter coverage on main.
  - Test helpers: `test/utils/TimelockOps.sol` (schedule → wait → execute, single and batch, expect-revert, state
    errors) and `test/utils/GovernanceFixtures.sol` (every built contract handed to the CuratedTimelock).
  - Tests:
    - `test/unit/CuratedTimelock.t.sol`: delay bounds at both edges and just beyond, constructor and `updateDelay`,
      plus the role setup.
    - `test/unit/Timelock.t.sol`: no bypass, including `test_guardianMultisig_canCancel_cannotScheduleOrExecute`
      (T29).
    - `test/fuzz/Bounds.fuzz.t.sol`: `testFuzz_boundsEnforced_*` for every bounded setter on main, executed through
      the timelock (T9).
    - `test/invariant/Governance.invariant.t.sol`: random actors, including the governance and guardian multisigs as
      separate addresses, across every route.

### H1: replay exporter (replay/exporter)
- **H1 replay exporter** (`replay/exporter/`, Python). It turns Base 0.30% swaps (Parquet) and Binance 1 s klines
  into ordered replay events, one deterministic `events-<day>.jsonl.gz` per UTC day. Each event is
  `{ts, block, kind: oracleUpdate|swap, fields}`.
  - It writes optional plain-JSON chunks for `vm.parseJson` (one homogeneous array per kind), a manifest, and a JSON
    state checkpoint between per-day processes.
  - Oracle updates come from G1's `ReferenceState` and `PushPolicy`: signal, deviation 10 bps, heartbeat 300 s,
    with `sizeBps` capped at 65,535 and an alert. They are placed at the first block whose timestamp is at or after
    the observation time plus the keeper latency (default 1 s; 0 and 2 s supported).
  - Tie rule within a block: `auto` (update first only when latency is 0), `swaps-first` or `update-first`.
  - Placement is asserted against the real oracle's checks: `maxUpdateAge` 60 s and `maxFutureDrift` 1 s.
  - Block-time segments are fitted from the swaps and every swap is checked against them. 2026-11-05 switches from
    2 s to 0.2 s blocks at derived block 53,556,128 (18:00:01 UTC). The block is flagged as derived, with its
    uncertain window.
  - CLI `python -m replay.exporter export|days|fixture|merge`. The `days` command runs one process per day and stops
    without retrying if a process fails.
  - Committed fixture `test/fixtures/replay/`: the G1 CI hour (2026-11-21 06:00–07:00 UTC) on base_030, 604 events.
  - 105 pytest tests in `replay/tests/`.

### F1 — role matrix (design/roles.md, test/utils/RoleMatrix.sol)
- **F1 roles**: `design/roles.md` lists every role, who holds it, and the functions each role may call, for the built
  contracts (hook, oracle, four triggers, RiskEngine) and the interface-only ones (strategy, vault, hedge reporter,
  Guardian). It records the owner decisions of 2026-12-03:
  - only the Guardian contract holds GUARDIAN_ROLE on the targets;
  - the monitor may tighten surcharge, fallback and deposits; only the multisig may `enterExit`;
  - relax provenance: the multisig clears monitor-set flags, the timelock clears the rest; re-asserting a set flag
    reverts for everyone;
  - withdrawals are never pausable;
  - one KEEPER_ROLE (accepted trade-off); the multisig can revoke keepers at once but never grant them;
  - plain AccessControl with the timelock as sole admin;
  - G4 alerts on role events;
  - the S1 handover order and checks.
  - `test/utils/RoleMatrix.sol`: shared checks for E, F3/F4, I1 and I2. It rebuilds role holders from
    RoleGranted/RoleRevoked events (plain AccessControl is not enumerable) and provides `assertSoleAdmin`,
    `assertGuardianIsContractOnly`, `assertRoleAdminsDefault`, `assertHandedOver`, `handOver` and
    `assertCallUnauthorized`.
  - `test/unit/Roles.t.sol`: 28 tests (8 fuzz) on the real contracts after the S1 handover; 2 encode the post-D5 hook
    rule and are skipped until D5 merges.
  - Interface change `design/changes/F1.md`, **approved 2026-12-03**, with the exact diff in §5:
    - IGuardian: provenance NatSpec, the `setBy(uint8)` view and `Guardian__InvalidFlag`, `enterExit` GUARDIAN_ROLE
      only, `revokeKeeper(address,bytes32)` and `KeeperRevoked`;
    - `revokeKeeper(address)` on IStrategyManager and ICuratedVault;
    - relax NatSpec on ICuratedHook, IStrategyManager and ICuratedVault;
    - GUARDIAN_FLAG_* and SET_BY_* constants in CuratedTypes.
    - The hook's relax branch (H-a) lands in D5.

### D4 — afterSwap accounting (fail-open)
- D4: `CuratedHook._afterSwap`.
  - Reads this swap's pricing from transient storage (`_swapPricing()`, only inside the swap) and the post-swap slot0, then builds the `SwapRecord`. When the oracle read failed, `oracleAge` is `type(uint256).max` and `oraclePrice` is 0, in both the record and `SwapClassified`.
  - Calls `IRiskEngine.recordSwap` through `SafeCall.callExact` (riskGas cap, exactly 192 bytes). On success: `HedgeIntentRaised` (`HedgeBand.fromUpdate`) iff `RISK_FLAG_HEDGE_NEEDED`, `OutOfRange` iff `RISK_FLAG_LEFT_RANGE`.
  - A failed call or an out-of-bounds `RiskUpdate` raises `Alert(RISK_FAILED)` and no hedge or range events (`_validRiskUpdate`: |deltaBook|, |hedgePosition| ≤ int256.max/2; ticks within [MIN_TICK, MAX_TICK]; tickLower < tickUpper when LEFT_RANGE is set).
  - Emits `SwapClassified`, then the alerts, also while paused: at most one oracle alert (FAILED 0 > STALE age > AGE age), TRIGGER_FAILED, and POOL_ORACLE_DEVIATION (bps rounded up, post-swap pool sqrtPrice vs oracle sqrtPriceX96, overflow-free, saturating).
  - The only revert left is `SafeCall__InsufficientGas` (T22).
- D4: the internal `Pricing` struct and transient storage carry the oracle's sqrtPriceX96 (for the deviation alert).
- D4: test harness `test/utils/CuratedHookHarness.sol` (moved out of the D3 transient test). Mock default config `riskGas` raised to 500k (MockRiskEngine stores the whole record). The whole-swap snapshots are renamed `test_gas_beforeSwap_<case>` → `test_gas_swap_<case>` (both callbacks) and run with the real C2 RiskEngine behind afterSwap. `_beforeSwap` / `_afterSwap` are now `virtual` (no behaviour or gas change) so the test-only gas probe can time them step by step. New `test/gas/CuratedHookGasBreakdown.t.sol`: per-step afterSwap gas, plus the marginal gas over a no-op-hook pool and a hookless pool.

### G1 — oracle updater (keepers/oracle_updater)
- **G1 oracle updater** (`keepers/oracle_updater/`, Python). It is now the single definition of the reference
  (ETHUSDT ÷ 60 s median USDCUSDT) and of lastMove (> 5 bps 1 s ETHUSDT move, `sizeBps = ceil(|r| bps)` clamped to 65,535 with the true direction and an alert,
  `design/lastmove_spec.md` §5), in
  streaming and vectorised forms; H1 imports it.
  - Contents: Binance file sources behind a `BarSource` interface; exact 1e18 price and `sqrtPriceX96`; EIP-712
    signing by N keys; the push policy (signal + deviation 10 bps + 300 s heartbeat; no 1 s pushes); a replay driver
    (JSONL and/or an Anvil submitter that signs `oracle.hashUpdate`); a cost tool.
  - Tests: reproduces research c1 bit-for-bit on both fixture days and on the committed CI hour.
  - Design note `design/changes/G1-oracle-typed-data.md` (accepted): §3 records the owner's push-rule and staleness
    decisions.

---

## Task report

### A2 — lastMove spec (off-chain)
- **A2 lastMove spec** (`design/lastmove_spec.md`): the normative off-chain definition of the oracle's `lastMove`.
  - Rule: the latest second whose ETHUSDT 1 s log return exceeds MOVE_BPS (strict). `direction = sign(r)`,
    `sizeBps = ceil(|r| × 1e4)`, timestamp = bar-close second. Computed in float64 bit for bit as research c1, with the
    exact definition alongside. At 5 bps the two are identical (checked over 3.2M boundary tick pairs). A 1-ulp caveat
    applies at m ∈ {9, 17, 18, 34, 36, 39}.
  - `sizeBps` is clamped to 65,535 with an alert (owner).
  - Gaps (owner decision 2026-12-03): the return across missing seconds counts. Gaps are counted, and a gap > 60 s is a
    feed outage reported to G4. The fixture days and 90 days of data have no gaps.
  - Updater MOVE_BPS == trigger moveBps, changed together (owner decision 2026-12-03; I2 scripts assert it, G4 alerts).
  - How A1 stores the record and B1 reads it; carry rule; consistency checks in G1, H1 and G4.
  - Finding: on 24% of moves (90 days; 34.8% on the high-vol fixture day, 2.3% on the median one), an
    opposite-direction move overwrites the record within W. The research uses the same single record.
- `design/changes/A2.md`: proposal for one move record per direction (fits A1's 2 slots; 224-byte read). Not
  implemented: it changes the frozen interfaces, and a backtest is recommended first.
- `test/fixtures/a2/lastmove_vectors.json` (15 vectors, 57 bars) generated by `test/reference/gen_lastmove_vectors.py`.
  The generator asserts float64 == exact Decimal on every bar.
- `test/reference/lastmove_day_stats.py`: gap and opposite-move statistics per Binance daily file (streaming).
- `test/unit/LastMoveSpec.t.sol`: every vector bar pushed through PriceOracle (A1) and read by TimeWindowTrigger (B1)
  at ages 0, W and W + 1 in both swap directions; read-only against both contracts.

### D3 — beforeSwap pricing (fail-open)
- D3: `CuratedHook._price`, shared by `beforeSwap` and `quoteFee`.
  - The oracle `read()` goes through `SafeCall.staticcallExact` (oracleGas cap, exactly 192 bytes), followed by value checks: non-zero price and timestamp, sqrtPriceX96 within [MIN_SQRT_PRICE, MAX_SQRT_PRICE), direction ∈ {-1, 0, 1}, and ts ≤ now + `MAX_ORACLE_FUTURE_DRIFT` (5 s = A1 `MAX_MAX_FUTURE_DRIFT`; a timestamp up to 5 s ahead counts as age 0, and `now − ts` is never computed for ts > now).
  - Surcharge paused → base fee, `SURCHARGE_PAUSED`. This takes precedence over the oracle outcomes; the oracle is still read and recorded.
  - age > maxOracleAge → `ORACLE_STALE`.
  - The trigger `multiplier()` goes through `SafeCall.staticcallExact` (triggerGas cap, exactly 32 bytes) with the pre-swap pool price, which is read from the PoolManager via StateLibrary (trusted caller, not through SafeCall; see NatSpec).
  - fee = `FeeClamp.fee(baseFee, min(m, cap), cap, minFee, maxFee)`. Every failure falls back to the base fee; the only revert is `SafeCall__InsufficientGas` (T22).
- D3: every `beforeSwap` writes the full pricing result (fee, multiplier, reason, oracle ok, oracle age, oracle price) to Solidity `transient` state, on every path including fail-open and paused. `_swapPricing()` reads it for D4's afterSwap.
- D3: `CuratedHookFixtures`: the mock default config gets generous gas caps (50k / 50k / 150k), because the mocks keep unpacked state. `budgetHookConfig()` keeps the §12 budget caps for the real contracts.

### D2 — liquidity gate
- D2: `CuratedHook` liquidity gate. `beforeAddLiquidity` and `beforeRemoveLiquidity` revert `CuratedHook__NotStrategyManager(sender)` unless `sender` is the registered StrategyManager. The strategy calls the PoolManager itself inside its own unlock callback; routers and every third party are rejected (no third-party or JIT liquidity, ARCHITECTURE §3, §11). Donation stays ungated (no beforeDonate permission in v1; it can only add value to the strategy's position), as noted in NatSpec.
- D2: `test/mocks/MockLiquidityStrategy.sol`, a shared StrategyManager stand-in that adds and removes liquidity through its own `unlockCallback` (PoolManager-only), settling and taking native ETH and USDC. `CuratedHookFixtures` registers it and seeds the pool through it (`strategyModifyLiquidity`).

### D1 — CuratedHook skeleton
- D1: `src/CuratedHook.sol` on OpenZeppelin `BaseHook` + `AccessControl`, implementing `ICuratedHook`:
  - exactly the v1 permissions;
  - constructor `(pm, admin, usdc, oracle, trigger, riskEngine, HookConfig)` with `usdc` immutable; zero addresses and invalid configs revert `CuratedHook__ParameterOutOfBounds`;
  - views; `registerStrategyManager` (DEFAULT_ADMIN_ROLE, once, non-zero).
  - `beforeInitialize`, admin-only init (owner decision 2026-12-03): the sender must hold DEFAULT_ADMIN_ROLE at the time, else OZ `AccessControlUnauthorizedAccount`. The whole PoolKey must match: currency0 = native ETH, currency1 = USDC and hooks = this (`ParameterOutOfBounds`), fee = DYNAMIC_FEE_FLAG (`NotDynamicFee`), tickSpacing = 60 (`InvalidTickSpacing`). A strategy must be registered (`StrategyNotRegistered`), and the hook binds one pool only (`PoolAlreadyBound`).
  - `afterInitialize` binds the key and emits `PoolBound`.
  - Setters with access control and events. Timelock (DEFAULT_ADMIN_ROLE): oracle, trigger, RiskEngine, config (FeeClamp config check plus oracleAlertAge < maxOracleAge), maxMultiplier in [1x, 2x], pause and unpause. Guardian: only lower k and only pause (`NotRiskReducing`).
  - D2–D4 callbacks are stubs. `_price` returns the base fee at 1x and is shared by `beforeSwap` and `quoteFee`. No external calls yet; call-out targets and gas caps are already in place for SafeCall (D3/D4).
- D1: `test/utils/CuratedHookFixtures.sol`, the lane D test base on T0.3 `Fixtures`: CuratedHook with mock trigger, RiskEngine and StrategyManager, the default `HookConfig` (ARCHITECTURE §12), the strategy registered before init.

### A3 — oracle gas profile
- **A3 gas profile** (`design/gas.md`): `PriceOracle.read` and `update` on osaka and prague.
  - `read()`: 5,386 in-cap cold; 8,657 → 2,161 cold → warm from a contract. Recommendation for the owner: an
    `oracleGas` cap of ≈ 10.8k. The 12k cap in ARCHITECTURE §12 stands until the owner decides.
  - `update()` real Anvil receipts: 57,642 (2-of-3, steady state), 90,855 (first update), ≈ +7.4k per extra
    signature, 54,854 for a heartbeat at an unchanged price. Osaka and prague give the same gas.
  - L1 data-fee estimate from Base `GasPriceOracle.getL1Fee` (formula, snapshot block 65,706,700): 2.01e-8 ETH per
    2-of-3 push.
  - Cost per day, quorum 2, final push rule (signal + deviation 10 bps + heartbeat 300 s, G1's counts at 87dffd5:
    2,419 / 725 pushes): $1.51 / $4.84 (high day), $0.45 / $1.45 (median day), at p50 / p90 priority fee with G1's
    snapshot, with the L1 fee shown separately.
  - Corrects the A1 report: forge runs with `isolate = true`, so in-test `update()` numbers are full isolated-transaction
    gas, 3.3–4.4k above real receipts (receipt-vs-test table in `design/gas.md` §3).
- `test/gas/PriceOracleGasProfile.t.sol`: `test_gas_update_{first,signal,deviation,heartbeat,recovery,n1..n5}` and
  `test_gas_read_coldAndWarm`. They are regression guards (≤ A3 baseline + 10%) and also assert that the EIP-7623 floor
  doesn't bind.
- `script/OracleGasProfile.s.sol`: manual Anvil receipt profile (not run by CI).

### A1 PriceOracle
- **A1 PriceOracle** (`src/PriceOracle.sol`): N-of-M EIP-712 signed push oracle implementing `IPriceOracle`.
  - Typed data per `design/changes/G1-oracle-typed-data.md`: domain `CuratedPriceOracle` / `1`, narrow types, every value range-checked before hashing.
  - Signatures: strictly ascending by signer, so no duplicates.
  - Quorum: a majority (`M/2 < quorum ≤ M`), enforced on `setQuorum`, grant, revoke and renounce.
  - Timestamps: strictly increasing; at most `maxFutureDrift` (1 s) ahead and at most `maxUpdateAge` (60 s, new) behind `block.timestamp`.
  - lastMove rules: `timestamp == 0 ⇔ direction == 0 ⇔ sizeBps == 0`; not after the update; never earlier than the stored one; a carried lastMove must equal the stored one field for field.
  - `sqrtPriceX96` (pool orientation) must match `price` within 1 bp.
  - Change bound with time-scaled recovery: allowed = `maxChangeBps` (150) + `recoveryRateBps` (5 bps/s) × Δt. A 30% crash is admitted 570 s after the last accepted update.
  - State packed in 2 slots. `read()` always returns 192 bytes and costs 5,386 gas in-cap cold (budget 6k).
  - New implementation-level items:
    - error `PriceOracle__UpdateTooOld`;
    - events `MaxUpdateAgeSet` and `RecoveryRateBpsSet`;
    - setters `setMaxUpdateAge` [10, 300] and `setRecoveryRateBps` [1, 100];
    - views `allowedChangeBps`, `sqrtPriceMatches` and `signerCount`.
- Tests:
  - `test/unit/PriceOracle.t.sol` (79);
  - `test/fuzz/PriceOracle.fuzz.t.sol` (12);
  - `test/invariant/PriceOracle.invariant.t.sol` (3 invariants and an `afterInvariant` exercise check);
  - `test/gas/PriceOracleGas.t.sol` (`CallOutGasBase` instance plus `update()` gas by N);
  - `test/unit/PriceOracleSignedVectors.t.sol` (G1 Python vectors, skipped until the fixture lands);
  - helpers in `test/unit/PriceOracleTestBase.sol`.

### Hook initialization (owner decision 2026-12-03)
- `beforeInitialize` is admin-only and checks the whole PoolKey against constructor immutables (native ETH, USDC, dynamic fee, 60, this); one pool only. Deploy order: deploy → initialize → bind RiskEngine → assert → renounce. E1 rejects the first liquidity add at an off price. After the handover the timelock may initialize a still-unbound hook (recovery); after binding nobody can. No deployment (testnet included) until D5's setter bounds are merged. New threat T25 (init front-run). ARCHITECTURE §4 `afterInitialize` aligned with the frozen interface. BACKLOG D1, E1, I2; sequence S1.

### T0.3 Test harness

- T0.3: `test/utils/Fixtures.sol`, the shared v4 test base for D, E and I1. It deploys the PoolManager (from its artifact), the v4 swap and modifyLiquidity test routers, a 6-decimal USDC mock, `MockPriceOracle` and a hook mined at a v1-flag address (CREATE2 factory). It initializes the native-ETH/USDC dynamic-fee pool (tickSpacing 60, tick −195,600) and seeds liquidity. Helpers cover liquidity and swaps, oracle price/sqrtPrice/lastMove, USDC/ETH price ↔ sqrtPriceX96 conversion, `coolCallOuts` for cold-gas measurements, time warping and labelled actors.
- T0.3: `test/mocks/FeeOverrideV1Hook.sol`, a v1-flag hook whose `beforeSwap` returns a settable fee with `OVERRIDE_FEE_FLAG`.

### Oracle and build (owner decisions 2026-12-03)
- A1: time-scaled recovery for `maxChangeBps` (+ 5 bps/s, timelock [1, 100]; a 30% crash admitted in 570 s); majority quorum; `maxUpdateAge` 60 s. ARCHITECTURE §6, BACKLOG A1, threat model T2.
- `[profile.coverage]` uses its own `out-coverage/` and `cache-coverage/`, so its 200-run PoolManager no longer sits next to the default one in `out/` (ambiguous `deployCode`).

### Process (owner decisions 2026-12-03)
- CLAUDE.md: a required check failing in code the PR didn't touch is reproduced on `main`; if pre-existing, the owning lane fixes it first (regression test + fix) and the PR waits; never patch another lane's code in a PR.
- CLAUDE.md: CI's Coverage job is the gate; lanes run coverage locally only on their own files (or skip it when memory is low and say so); at most five Claude sessions at once.

### B4 FeeClamp
- B4: `FeeClamp` library (`src/libraries/FeeClamp.sol`): fee = clamp(⌈baseFee × min(m, maxMultiplierWad) / 1e18⌉, lo, hi) with hi = min(maxFee, MAX_LP_FEE), lo = min(minFee, hi). Rounds up only with a remainder (owner decision; m = 1x returns exactly baseFee, exact products at minFee/maxFee return that bound), always clamps (also m = 1x: the fail-open base-fee path `fee(baseFee, 1e18, …)` is clamped too), never reverts for any input. `isValidConfig` (minFee ≤ baseFee ≤ maxFee ≤ MAX_LP_FEE, 1x ≤ cap ≤ 2x; the cap ≥ 1x rule is an owner condition) for the hook's setters (D5). 379 gas inline (saturating branch 287). Fuzz: never exceeds the bounds; exact-ceiling reference.

### B3 CounterMoveDiscount + CompositeTrigger
- B3: `CounterMoveDiscount` (`src/CounterMoveDiscount.sol`): discount for swaps against a recent qualifying move; off by default (disabled, discount 1.0), discount ∈ [0.8, 1.0] (owner decision). `CompositeTrigger` (`src/CompositeTrigger.sol`): TimeWindow + Gap + CounterMove rules inside one contract (no sub-trigger calls), one SLOAD, never reverts; owner combination rule (max k of the surcharge rules that fire, else the discount, else 1x; a surcharged swap is never discounted; a rule that can't evaluate doesn't fire); defaults TimeWindow on (12 s / 5 / 2.0), Gap off (δ a required constructor argument), CounterMove off. Shared pure rules in `src/libraries/TriggerRules.sol`; B1/B2 unchanged, equivalence proven by fuzzing. Worst case 5,083 gas in-cap with all rules on (budget 5.5k, owner decision).

### C3 Hedge-band logic
- `src/libraries/HedgeBand.sol`: the hedge-band rule and the `HedgeIntent` both emitters build. gap = Δ_book + hedgePosition (signed; a short hedge is negative). `isNeeded` = |gap| > band (strict); `build`; `fromUpdate(RiskUpdate)` for the hook; `fromEngine(IRiskEngine, sqrtPriceX96)` for the strategy. Both stamp `block.timestamp`.
- **Who emits `ICuratedEvents.HedgeIntentRaised` (for lanes D and E):**
  - **Hook (D4):** after a swap, `(needed, intent) = HedgeBand.fromUpdate(update)`; emit only if `needed` (the RiskEngine's `RISK_FLAG_HEDGE_NEEDED`). D4's tests assert it.
  - **StrategyManager (E1–E4):** after EVERY re-centre, pull and restore: push the new position with `IRiskEngine.setPosition`, then `(, intent) = HedgeBand.fromEngine(riskEngine, sqrtPriceX96)` and emit, inside the band or not. E1–E4's tests assert it.
  - **RiskEngine (C2):** computes only; emits nothing.
- **Band on the strategy side** (integrator decision, option a): `IRiskEngine.hedgeBand()` as is: the current pushed position valued at the last swap's pool price. It follows `setPosition` at once but at a possibly older price; after a pull it is 0 and Δ_book is the idle ETH. The intent is informational: the keeper (G3) sizes the trade.
- Tests: `test/unit/HedgeBand.t.sol` (truth table for short, long and zero hedges at, below and above the band; struct fields; hook-side builder against the RiskEngine flag; re-centre coupling through a test-only `StrategyCouplingHarness` on the real RiskEngine: re-centre, re-centre inside the band, pull, restore, each followed by `HedgeIntentRaised`; band valued at the last swap's price; README §12 rebalancing steps t0–t4 reproduced with `isNeeded`), `test/fuzz/HedgeBand.fuzz.t.sol` (rule vs direct reference; `fromUpdate` vs the real engine's flag).

### CI: fuzz seeds (owner decision 2026-12-03)
- The required Differential check runs with a fixed fuzz seed (explicit in `[profile.diff.fuzz]`). New non-required `.github/workflows/nightly.yml`: the `ci` and `diff` suites with a random seed (printed; re-runnable on demand) and more runs, with persisted fuzz/invariant failures carried between nights by `actions/cache`. Failure persistence explicit in `foundry.toml`. Every failure found becomes a named regression test (CLAUDE.md). README CI section brought up to date (six jobs, `diff` and `coverage` profiles).

### B2 GapTrigger
- B2: `GapTrigger` (`src/GapTrigger.sol`), an `IToxicityTrigger` for the research Step 4 fee-relative deviation: d = −sign(q)·(P_pool − P_ref)/P_ref, x = d − fee, m = k iff x > δ (strict), else 1x. P_pool from the swap's pre-swap `sqrtPriceX96`; P_ref = `oracle.price`; fee = immutable `baseFeePips` (must equal `HookConfig.baseFee`; protocol fee assumed 0). δ in signed pips, no default, bounded [−1_000, 2_000] (owner decision); k ∈ [1.0, 2.0]; both timelock-settable with events. Exact integer comparison, never reverts; worst case 3,711 gas in-cap (budget 4k, cap 8k). Matches the research definition on 280 real Base swaps (fixture) and the Python reference under ffi fuzz; 100% coverage.

### C2 RiskEngine
- `src/RiskEngine.sol` implements the frozen `IRiskEngine` (unchanged). `recordSwap`: hook only; flagged/unflagged volume (|amount1|, USDC) and LP fee (input × feePips; ETH fees at the oracle price, or the pool price after the swap if the oracle read failed); oracle-alert (age > `oracleAlertAge`, failed reads excluded), oracle-stale (`FEE_REASON_ORACLE_STALE`) and fail-open (oracle or trigger failed) counters; Δ_book = position Δ (rounded up, `LPMath`) + idle ETH; band = `bandEthPer10k` × LP position value (rounded down) / $10K; `RISK_FLAG_HEDGE_NEEDED` when |Δ_book + hedge| > band; `RISK_FLAG_LEFT_RANGE` when the previous swap's tick was in [tickLower, tickUpper) and this one is not. One position, no loops, no book functions. Returns exactly 192 bytes.
- Storage: five packed slots read per swap (S0 config: hook, band, alert age; S1 counters, lastUpdate, lastTick; S2 volumes and fees; S3 last sqrtPrice and hedge; S4 position and idle ETH), three written (S1–S3). Δ_book is not stored: `riskState().deltaBook`, `deltaBookAt` and `hedgeBand()` compute it from S3 + S4.
- Wiring (owner decision): one-time `bind(hook, strategyManager, hedgeReporter)`, DEFAULT_ADMIN_ROLE only, reverts if already bound or any address is zero, emits `Bound`, checks the alert age against the hook's `maxOracleAge`, and writes non-zero sentinels into S1–S3 so the first swap fits the gas budget. Counters and flows start at 1; `riskState()` reports them net of it. Before `bind`, `recordSwap` reverts `RiskEngine__NotHook` (the hook's fail-open path absorbs it). Bound addresses are readable through `hook()`, `strategyManager()`, `hedgeReporter()`.
- Parameters (timelock, bounded, with events): `setHedgeBand` in [`MIN_BAND_ETH_PER_10K`, `MAX_BAND_ETH_PER_10K`] = [0.5, 1.0] ETH per $10K (default 0.5); `setOracleAlertAge` (default 330 s; must equal the hook's `HookConfig.oracleAlertAge`). Owner rule: heartbeat < oracleAlertAge < maxOracleAge, not a fixed range. The constructor and the setter before bind require > 0 and uint32; `bind` and, once bound, the setter require `oracleAlertAge < ICuratedHook(hook).config().maxOracleAge` (`RiskEngine__ParameterOutOfBounds`). The lower bound and equality with the hook are asserted in D5 and the deploy script.
- `LPMath.amountsRawAt`: raw amounts with the range given as sqrt prices (the RiskEngine computes them once per swap); the tick-based raw functions use it.
- Tests: `test/unit/RiskEngine.t.sol` (bind: twice, zero address, non-admin, after the admin renounced to the timelock; recordSwap before bind; access control; every counter and flag path; 192-byte return; parameter bounds and events; views agree with the returned update), `test/fuzz/RiskEngine.fuzz.t.sol` (Δ_book and band against LPMath, the hedge-band rule, the fee formula), `test/invariant/RiskEngine.invariant.t.sol` (counters and flows equal the hook's ghost totals, never decrease, flagged ≤ total), `test/gas/RiskEngineGas.t.sol` (`CallOutGasBase` instance: `test_gas_afterSwap_recordSwap`, `test_gas_afterSwap_recordSwapFirstAfterBind`).

### B1 TimeWindowTrigger
- B1: `TimeWindowTrigger` (`src/TimeWindowTrigger.sol`), the default `IToxicityTrigger`. Returns k when the oracle's last move is strictly larger than `moveBps`, at most `W` s old (inclusive; a future timestamp counts as age 0) and in the swap's direction (up-move → `zeroForOne == false`, down-move → `zeroForOne == true`); otherwise 1x. Never reverts; one SLOAD; worst case 3,290 gas in-cap (budget 4k, cap 8k), 6,797 caller-side cold. Parameters (defaults W = 12 s, moveBps = 5, k = 2.0) are set by DEFAULT_ADMIN_ROLE (timelock) within W ∈ {1, 2, 5, 12}, k ∈ [1.0, 2.0], moveBps ∈ [1, 50] (owner decision), each with an event. Tests: exhaustive truth table (direction × side × age × size, 560 rows), fuzzing over W, k, moveBps, age and direction, and gas tests on `CallOutGasBase`; 100% coverage.

### C1 LPMath
- `src/libraries/LPMath.sol`: port of `test/reference/lp_math.py`. Human/WAD layer (amounts, value, xMax, liquidityFromValue, Δ, Γ, cash gamma, LVR rate, σ_fee, book lActive/Δ/Γ, strip bucket weights) and raw layer for an on-chain position at `sqrtPriceX96` via v4 `TickMath`/`SqrtPriceMath` (amounts, Δ, value, Γ, cash gamma; ETH/USDC 18/6 pool orientation).
- Rounding (review checklist §2 Maths): amounts, values, `xMax` and `liquidityFromValue` round down; Δ, Γ, cash gamma (and the strip bucket weights, a Δ decomposition) round toward the larger magnitude; `lvrRate` (a cost) rounds up; `sigmaFee` (a metric) floors. Every √ and division has a stated direction; products and divisions use v4-core `FullMath`, √ uses OZ `Math.sqrt`.
- Fixture: every value in `test/fixtures/vectors.json` within 0.1% of `reference` (`test/unit/LPMathVectors.t.sol`, default profile), including rebalancing `hedgeTradeEth` via the fixture's band rule in the test (C3 owns the real hedge-band logic).
- Unit tests (range edges, reverts, raw layer vs `SqrtPriceMath`, `sqrtWad`, rounding pins against exact values) and property fuzz (value identity, Greek signs, Δ monotone, continuity at bounds, raw vs WAD layer, `sqrtWad` exact floor).
- `diff/` (profile `diff`): differential fuzz vs `lp_math.py` (`LPMathDifferential.t.sol`) and rounding-direction fuzz vs exact references (`LPMathRounding.t.sol`: Python `Decimal` at 80 digits, `Fraction` for the raw Greeks) through `test/reference/lp_math_ffi.py`.

### Process and backlog (owner decisions 2026-12-03)
- CLAUDE.md: never `git commit -a` / `git add -A` / `git add .`, always explicit paths; merge order C → B → A → F → D → E applies to Solidity lanes, G and H merge as soon as accepted (G before H).
- BACKLOG D4: a gas test on the swap path that emits `HedgeIntentRaised`. G1/H1: streaming day reads and peak memory per day. H1: manifest with source paths, checksums and push settings. H4: 2026-11-21 (a Saturday) is never used alone for elasticity conclusions.

### Gas reallocation (owner decision 2026-12-03)
- Trigger budget 4k → 5.5k (cap 11k), RiskEngine `recordSwap` 38k → 36.5k in-cap (cap 73k); oracle 6k unchanged. Sum 48k and caps 96k unchanged, so the integrator margin (≈ 119.9k) and spend target hold. Reason: `CompositeTrigger` with all rules on measures 5,083 in-cap; RiskEngine measures 28,047. `GasBudget.sol`, ARCHITECTURE §12, BACKLOG B1/B3/C2, review checklist.

### Trigger combination (owner decisions 2026-12-03)
- `CounterMoveDiscount` discount bounded to [0.8, 1.0], default 1.0. `CompositeTrigger`: largest firing surcharge k, else the discount, else 1x; a surcharged swap is never discounted. ARCHITECTURE §5, BACKLOG B3.

### Oracle alert age bound (owner decision 2026-12-03)
- Invariant heartbeat < `oracleAlertAge` < `maxOracleAge` (300 < 330 < 360 today). On-chain: hook `setConfig`, RiskEngine setter and `bind` (via `hook.config()`) enforce `oracleAlertAge < maxOracleAge`. The lower bound and RiskEngine == hook are asserted in D5 tests and the deploy/parameter-change scripts (I2). ARCHITECTURE §12, BACKLOG C2/D5/I2.

### CI
- `coverage` profile without the v4-core compilation restrictions; the CI coverage job uses it. Before this, any `src/` file importing v4-core (FullMath, TickMath, …) reported 0 hits on executed lines. Found by lane B (B2).

### Oracle push rule and staleness (owner decisions 2026-12-03; ARCHITECTURE v1.5)
- Accepted `design/changes/G1-oracle-typed-data.md`: EIP-712 typed data with narrow types; lastMove = ETHUSDT 1 s return, `sizeBps` = ceil; direction +1 = ETH up; A2's on-chain consistency check dropped.
- Push on signal, price deviation (> 10 bps, price only) and a 300 s heartbeat; trigger uses `lastMove` within W; price and NAV staleness 360 s, `oracleAlertAge` 330 s; `maxChangeBps` 150 with a recovery path (A1); deposit/withdraw haircut = deviation band.
- Trigger `moveBps` bounded to [1, 50]; GapTrigger δ in signed pips, bounded [−1_000, 2_000], no default; RiskEngine wired by a one-time admin `bind` (sequence S1). BACKLOG A1, A2, B1, E1, E5, G1 updated; sequences S2/S3/S4, threat model T1/T2/T3, interface map and review checklist updated.

### Integration setup (after `v1-frozen`)
- Coverage gate rewritten in Python (`.github/scripts/coverage_gate.py`): inline-assembly lines are excluded only for files on `.github/coverage-assembly-allowlist.txt` whose named behaviour tests exist. Any other assembly fails the gate. SafeCall now has one named test per behaviour for both entry points.
- Gas baseline: `.gas-snapshot` committed (default profile, no fuzz/invariant). CI checks it exactly on `main` and reports diffs elsewhere; `.github/scripts/gas_diff.py` flags hook-callback tests more than 5% more expensive.
- README: minimum gas margin integrators must add to swaps (T22); ARCHITECTURE §12: provisional gas caps.
- `CLAUDE.md` session rules; `changes/` (changelog fragments) and `design/changes/` (interface-change requests).
- History rewritten to drop AI co-author trailers (trees unchanged; `v1-frozen` re-pointed).
- Swap-path gas targets: call-outs spend ≤ 60k, integrator margin ≤ 120k, `recordSwap` ≤ 40k. `test/utils/GasBudget.sol` holds the budget (6k / 4k / 38k in-cap; caps 2×). `test/gas/CallOutGas.t.sol` has the abstract `CallOutGasBase` (`test_gas_beforeSwap_*`, `test_gas_afterSwap_*`), which lanes instantiate with the real contracts, plus live budget-consistency and SafeCall-overhead checks (3 cold call-outs: 10.6k).
- Lane merges go through pull requests (CLAUDE.md, integrator section).
- CLAUDE.md: README.md, foundry.toml and `.github/workflows/*` are integrator-owned; ffi differential tests live in top-level `diff/`; coverage false negatives are listed in the PR for the integrator to decide (no restructuring of hook, vault or oracle code for the tool); five required checks, with Differential added once C1 lands.

### T0.2 Interfaces + mocks (tagged `v1-frozen`)
- `src/interfaces/`: ICuratedHook, IToxicityTrigger, IPriceOracle, IRiskEngine, IStrategyManager, ICuratedVault (ERC-4626 + FIFO queue), IHedgeReporter, IGuardian, plus ISwapAdapter, ILendingAdapter (off in v1), ICuratedEvents, Roles and CuratedTypes (structs, units, codes).
- Fail-open wire format: oracle `read()` returns 192 bytes, trigger `multiplier()` 32 bytes, RiskEngine `recordSwap()` 192 bytes; full-width types only, so any payload of the right length decodes without reverting.
- `src/libraries/SafeCall.sol`: excessively-safe call for every hook call-out (exact return length, no unbounded copy, full gas cap or revert `SafeCall__InsufficientGas`).
- Freeze review changes: oracle publishes `sqrtPriceX96` (pool orientation, validated against price within 1 bp); guardian uses four independent flags (`surchargeMode` {normal, reduced, off}, `fallbackActive`, `depositsPaused`, `exitMode`) instead of cumulative kill levels; no on-chain Reserve (margin is vault capital; strategy margin transfers to/from the venue; reports carry margin balance and cumulative transfers; NAV has `marginInTransit`); vault `maxQueueDelay` with anyone-can-process when overdue.
- `test/mocks/`: a mock per interface; `FailureModes` (revert, empty/short/long return, gas burn, 64 KB returnbomb); a working ERC-4626 + queue vault mock.
- Tests: `Interfaces.t.sol` (wire format, fail-open under caps, vault/queue/margin flows, guardian flags), `SafeCall.t.sol` (every failure mode, returnbomb vs naive call, full cap forwarded, insufficient gas reverts), `Vectors.t.sol` (fixture loads).
- `test/fixtures/vectors.json` and `test/reference/{lp_math.py, gen_vectors.py}` committed; `research/` stays local.
- `design/interface_map.md`, `design/sequences.md` (S1–S13), `design/threat_model.md` (T1–T24).
- ARCHITECTURE.md v1.4; BACKLOG.md updated to match.

### T0.1 follow-ups
- HookMiner unit tests (`test/unit/HookMiner.t.sol`): mined addresses carry exactly the six v1 flags and none of the other eight (fuzzed over deployer and constructor args); BaseHook rejects addresses with an extra, missing or return-delta flag; miner edge cases.
- `NoOpV1Hook` and `V1_FLAGS` moved to `test/mocks/NoOpV1Hook.sol` (shared by the smoke and miner tests).
- CI: `forge lint` job, report-only (Aderyn is retired upstream).
- Remappings: added `v4-core/` and `v4-periphery/` import styles (BACKLOG v1.3).
- ARCHITECTURE.md and BACKLOG.md updated to v1.3; `research/` is local-only (git-ignored).

### T0.1 Scaffold
- Foundry v1.10.1, Soldeer-only dependencies (no submodules), pinned: forge-std 1.17.0, OpenZeppelin Contracts 5.7.0, OpenZeppelin uniswap-hooks v1.2.1, v4-core `59d3ecf`, v4-periphery `3231810`, solmate `4b47a19`, permit2 `cc56ad0`. One v4-core in the tree.
- `foundry.toml`: solc 0.8.39 for our code (auto-detect for dependencies), `evm_version = osaka`, via_ir and optimizer, upstream settings for v4-core sources, fuzz/invariant settings, `ci` and `replay` profiles.
- Hand-maintained `remappings.txt` with package-style prefixes.
- CI: Soldeer install, fmt check, build with sizes, tests, coverage gate (≥ 90% on `src/`), Slither.
- Smoke test: PoolManager deployed from its artifact into a 0.8.39 test; BaseHook-derived hook with the v1 flags at a mined address; ETH/USDC dynamic-fee pool (tickSpacing 60) initialized.
- Removed `forge init` leftovers (`.gitmodules`, `foundry.lock`); renamed the design docs to `ARCHITECTURE.md` / `BACKLOG.md`; removed a leftover chat line from `curythm.md`.
