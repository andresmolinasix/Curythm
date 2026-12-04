# Build Backlog — Curated Liquidity Hook (Foundry · Soldeer · OpenZeppelin · Anvil replay)
 
> Source of truth for requirements: `ARCHITECTURE.md` (v1.4), the frozen interfaces in `src/interfaces/` (tag `v1-frozen`), `design/` (interface map, sequences, threat model), and the research inputs in `research/` (local only, git-ignored: `curated_route_v1.md`, `research_README.md`, `lp_math.py`). Values tests need are committed under `test/fixtures/` and `test/reference/`.
> This backlog is organized in **lanes** that can run in parallel after the interface freeze (T0.2). Each task has: goal, depends-on, deliverables, acceptance criteria, and a ready-to-paste prompt.
 
---
 
## 0. Conventions (apply to every task)
 
| Topic | Rule |
|---|---|
| Toolchain | Foundry **v1.10.1, pinned** (the upstream `stable` tag is stale; never run plain `foundryup`). Anvil for local chain, started with `--hardfork osaka` to match `evm_version`. |
| Compiler | **Production contracts** (`src/`): latest stable Solidity, exact pragma (0.8.39 as of Nov 2026). **Tests/scripts:** must not import v4-core `PoolManager`/`Deployers` directly (PoolManager pins exactly 0.8.26); deploy PoolManager in the harness with `deployCode` from its own artifact so tests stay on 0.8.39. If impossible, tests use `^0.8.26` and this is documented. `auto_detect_solc = true`; `via_ir = true`, optimizer on. |
| EVM version | `osaka` for development (Base has it since Azul, 2026-05-28). Unichain support to be confirmed before deploying there (I6). Anvil `--hardfork osaka`. |
| Dependencies | **Soldeer only, no git submodules.** Pin v4-core to the **exact commit v4-periphery pins**, and verify OpenZeppelin uniswap-hooks against it. Required: v4-core, v4-periphery, OZ uniswap-hooks, OZ Contracts, solmate, permit2, forge-std. Remappings must include the import styles the libraries use (`@uniswap/v4-core/`, `@openzeppelin/contracts/`, `solmate/`, `permit2/`, `v4-core/`, `v4-periphery/`). CI runs `forge soldeer install`. Pin exact versions in `foundry.toml [dependencies]`; commit `soldeer.lock`; **`remappings.txt` is hand-written** (`remappings_generate = false`), because Soldeer cannot generate the package-style prefixes. If a package is not in the Soldeer registry, add it as a Soldeer git dependency pinned to a commit. |
| Libraries | Uniswap v4-core, v4-periphery; **OpenZeppelin `uniswap-hooks`** (`BaseHook`, hook utilities) as the hook template; **OpenZeppelin Contracts** (ERC4626, AccessControl, TimelockController, Pausable, ReentrancyGuardTransient, EIP712/ECDSA). One version of v4-core across the tree. |
| Layout | `src/` (contracts), `src/interfaces/`, `src/libraries/`, `test/mocks/`, `test/utils/`, `test/unit/`, `test/fuzz/`, `test/invariant/`, `test/integration/`, `test/replay/`, `script/`, `keepers/` (off-chain), `replay/` (data pipeline), `design/`, `research/` (**local only, git-ignored**: research README with §12 vectors, `curated_route_v1.md`, `lp_math.py`), `test/fixtures/` (committed test data: `vectors.json` from README §12; `route_v1_targets.json` for I3), `test/reference/` (committed Python references: `lp_math.py`, `gen_vectors.py`). File names exactly `ARCHITECTURE.md`, `BACKLOG.md` (case-sensitive CI). |
| Branches | One branch per task ID (`lane-B/T-B1-time-window-trigger`). PRs must pass CI. |
| Mocks | Every lane codes against **interfaces + mocks** from T0.2, never against another lane's unfinished contract. |
| Tests | Unit + fuzz for every contract; invariants where state accumulates; `forge coverage` ≥ 90% lines on `src/`. |
| Data | Raw research data is read-only. Replay fixtures are generated into `replay/fixtures/` (git-ignored if large). |
| Done | Code + tests + NatSpec + a short `CHANGELOG` entry; acceptance criteria met; CI green. |
| Fail-open calls | Every call the hook makes goes through `src/libraries/SafeCall.sol` (exact length, bounded copy, full cap or revert). Never `try/catch` or a plain `(ok, data) = target.staticcall(...)` on the swap path. |
| Inline assembly | Only in files on `.github/coverage-assembly-allowlist.txt` (integrator approval), each with one named test per behaviour; any other assembly fails the coverage gate. |
| Gas | `.gas-snapshot` on `main` (default profile, no fuzz/invariant). Lanes do not commit it; the integrator regenerates it at each merge and reports the diff. A hook-callback test (`test_gas_<callback>_<case>`) more than 5% more expensive needs the owner's approval. |
| Lane workflow | Worktree per lane, rules in `CLAUDE.md`; changelog fragments in `changes/<task-id>.md`; interface-change requests in `design/changes/<task-id>.md`. The integrator merges in the order C → B → A → F → D → E → G/H. |
| Commits | Plain messages; no AI co-author trailers. |
 
---
 
## 1. Dependency graph
 
```
T0.1 Scaffold ──▶ T0.2 Interfaces + mocks (FREEZE) ──▶ T0.3 Test harness
                                   │
     ┌───────────┬──────────┬──────┴─────┬───────────┬───────────┬───────────┐
     ▼           ▼          ▼            ▼           ▼           ▼           ▼
  Lane A      Lane B     Lane C       Lane D      Lane E      Lane F      Lane G      Lane H
  Oracle      Triggers   Math/Risk    Hook        Strategy    Governance  Keepers     Replay data
                                                  + Vaults                (off-chain) pipeline
     └───────────┴──────────┴──────┬─────┴───────────┴───────────┴───────────┴───────────┘
                                   ▼
             I1 Integration (forge) ──▶ I2 Anvil E2E ──▶ I3 Historical replay + reconciliation
                                   ▼
             I4 Invariants & adversarial ──▶ I5 Security & gas ──▶ I6 Release candidate
```
 
Lanes A–H run **in parallel** after T0.3. Within a lane, tasks are sequential.
 
---
 
## 2. Phase 0 — Foundation (sequential)
 
### T0.1 Scaffold
- **Depends on:** —
- **Deliverables:** Foundry project; `foundry.toml` (compiler, EVM, via_ir, optimizer, fuzz/invariant runs, profiles `default`, `ci`, `replay`); Soldeer deps pinned; CI (build, test, fmt, coverage, slither, `forge lint` report-only); `.env.example`. **Status: done (`f097f67`).**
- **Acceptance:** `foundryup` run first; `forge build` and `forge test` pass on a clean clone with `forge soldeer install`; a smoke test imports OZ `BaseHook`, v4-core `Hooks`/`StateLibrary`/`TickMath` and compiles; no `.gitmodules`, no `foundry.lock`/`lib/` leftovers from `forge init`; one v4-core version in the tree; CI profile `ci` exists and CI runs soldeer install, tests, fmt, coverage, slither; first commit made.
- **Prompt:**
  > Scaffold a Foundry project for a Uniswap v4 hook. Use Soldeer only (no git submodules). Dependencies, pinned: Uniswap v4-core, v4-periphery, OpenZeppelin uniswap-hooks, OpenZeppelin Contracts. Verify the latest stable Solidity release and use it for our contracts with an exact pragma; keep auto_detect_solc so dependencies compile with their own pinned versions. Set evm_version to the newest hardfork supported by Base and Unichain (minimum cancun) and document the check. Enable via_ir and the optimizer. Add profiles default/ci/replay, GitHub Actions CI (build, test, fmt check, coverage, slither), and a README section "Setup". Confirm a single v4-core version across the tree. Stop and report versions chosen and any pragma conflicts.
 
### T0.2 Interfaces + mocks (FREEZE)
- **Depends on:** T0.1
- **Deliverables:** `src/interfaces/` — `ICuratedHook`, `IToxicityTrigger`, `IPriceOracle`, `IStrategyManager`, `ICuratedVault` (ERC-4626 + queue), `IRiskEngine`, `IHedgeReporter`, `IGuardian`, plus `ISwapAdapter`, `ILendingAdapter`, `ICuratedEvents`, `Roles`, `CuratedTypes`; `src/libraries/SafeCall.sol`; `test/mocks/` for each interface (with `FailureModes`); `test/fixtures/vectors.json` + `test/reference/lp_math.py`; `design/interface_map.md`, `design/sequences.md`, `design/threat_model.md`.
- **Acceptance:** compiles; every rule in ARCHITECTURE §4–§11 maps to an interface function or event (`design/interface_map.md`); fixed-size full-width returns for oracle (192 B), trigger (32 B) and RiskEngine (192 B); interfaces tagged `v1-frozen`. **Status: done (tag `v1-frozen`).** Changes after the tag need a design note in `design/changes/<task-id>.md` and integrator approval.
- **Prompt:**
  > From ARCHITECTURE.md v1.3, write Solidity interfaces only (no logic) for CuratedHook, IToxicityTrigger, IPriceOracle, IStrategyManager, ICuratedVault (one ERC-4626 vault, USDC asset, with buffer and withdrawal-queue functions: requestRedeem, processQueue, claim), IRiskEngine, IHedgeReporter and IGuardian, plus shared structs, events and custom errors. Add a mock for each in test/mocks. Produce design/interface_map.md mapping every rule in ARCHITECTURE §4–§11 to a function/event. Then tag the commit v1-frozen; later changes require a design note.
 
### T0.3 Test harness
- **Depends on:** T0.2
- **Deliverables:** `test/utils/Fixtures.sol`: deploy PoolManager, routers (swap / modifyLiquidity test routers), USDC mock (6 dec), native ETH handling, hook address mining (HookMiner / CREATE2 with flag bits), pool init with dynamic-fee flag and tickSpacing 60; helpers for oracle state, time warping, labelled actors.
- **Acceptance:** a smoke test deploys a no-op hook with the v1 permission flags, initializes the pool and performs a swap with a fee override. **Status: done.**
- **Prompt:**
  > Build test/utils/Fixtures.sol for Uniswap v4 tests: deploy PoolManager and test routers, a 6-decimal USDC mock, native ETH as currency0, mine a hook address with the v1 flags (beforeInitialize, afterInitialize, beforeAddLiquidity, beforeRemoveLiquidity, beforeSwap, afterSwap), initialize an ETH/USDC pool with the dynamic-fee flag and tickSpacing 60, and add helpers for oracle mocks, time warping and actors. Add a smoke test that swaps through a no-op hook returning an override fee.
 
---
 
## 3. Parallel lanes (start after T0.3)
 
### Lane A — Oracle
| ID | Task | Acceptance |
|---|---|---|
| A1 | `PriceOracle` per `design/changes/G1-oracle-typed-data.md` (accepted): N-of-M EIP-712 signed updates with the narrow typed data (`PriceUpdate(uint128 price,uint160 sqrtPriceX96,uint40 timestamp,LastMove lastMove)`, `LastMove(uint40,int8,uint16)`), values range-checked before hashing, signatures sorted by signer; strictly increasing timestamps, reject > ~1 s in the future; **sqrtPriceX96 checked against price (≤ 1 bp)**; `maxChangeBps` = 150 **with a time-scaled recovery path** (owner: + `recoveryRateBps` 5 bps/s × Δt, timelock [1, 100]); quorum a majority (M/2 < quorum ≤ M after every change); `maxUpdateAge` = 60 s (timelock [10, 300]); state packed in 2 slots; `read()` returns exactly 192 bytes and never reverts; `isStale(maxAge)` with maxAge 360 s. No on-chain move-consistency check | Unit + fuzz: rejects out-of-order / future / unsigned / below-quorum / out-of-range / over-bound / mismatched-sqrt updates; recovery path tested (a 30% crash is rejected at Δt ≤ 569 s and accepted at 570 s); majority quorum enforced on setQuorum/grant/revoke/renounce; updates older than 60 s rejected; Python-signed vectors (`test/fixtures/g1/signed_updates.json`) verify; **gas: `read()` ≤ 6k in-cap cold**, asserted by a `CallOutGasBase` instance (`test_gas_beforeSwap_oracleRead`) **Status: done.** |
| A2 | Last-move spec (**off-chain only**): move = ETHUSDT 1 s log return \|r\| > moveBps (strict); `direction` = sign(r); `sizeBps` = ceil(\|r\| bps); timestamp = bar-close second. Implemented once in `keepers/oracle_updater/reference.py` (G1) and shared by the replay (H1). The on-chain consistency check is **dropped** (design note §2); consistency is checked in replay (G1/H1) and by the monitor (G4). **Owner, 2026-12-03:** a return across k missing seconds counts as a move (as G1), gaps counted and alerted; updater `MOVE_BPS` == trigger `moveBps`, always changed together. Report the gap count and length distribution on the fixture days, and the share of signal events with two opposite-direction qualifying moves within W (> ~1% → proposal in `design/changes/A2.md` for one timestamp per direction, not implemented) | G1 reproduces research c1 on the fixture days (done in G1); G4 alerts on a disagreement **Status: done.** |
| A3 | Gas profile of `update` and `read` on target hardfork | Report in `design/gas.md` **Status: done.** |
| A4 | **Held oracle update** (owner, 2026-12-03; `design/changes/A4-held-update.md`): a recovery-bound rejection doesn't revert; `update()` returns `false`, records `heldSince` (first rejection since the last accepted update) and emits `UpdateHeld`; an accepted update clears it; `heldSince()` view. Interface diff applied by the integrator on the A4 branch, same PR as the implementation, then `v1-frozen` re-tag. Short lane A session | Storage still ≤ 2 slots; `read()` ≤ 6k in-cap; accepted/held `update` gas vs A3 receipts; tests: the 30% crash held then accepted, `heldSince` kept across holds and cleared on accept, other rejections still revert, fuzz around the bound |
 
**Prompt (A1):**
> Implement PriceOracle per IPriceOracle and the accepted design note design/changes/G1-oracle-typed-data.md: N-of-M EIP-712 signed updates with the note's narrow typed data (range-check every field before hashing), price (USDC per ETH, 1e18), sqrtPriceX96 (pool orientation, validated against price within SQRT_PRICE_TOLERANCE_BPS), timestamp and lastMove {timestamp, direction, sizeBps}; strictly increasing timestamps, reject timestamps > ~1 s ahead, signer quorum, maxChangeBps = 150 with a recovery path so a genuine crash cannot freeze the oracle (propose one in your plan); state in 2 storage slots; read() (192 bytes, never reverts) and isStale(maxAge). Use OpenZeppelin EIP712/ECDSA and AccessControl. Unit and fuzz tests for every rejection path; verify the Python-signed vectors in test/fixtures/g1/signed_updates.json.
 
### Lane B — Toxicity triggers
| ID | Task | Acceptance |
|---|---|---|
| B1 | `TimeWindowTrigger` (W, moveBps, k; timelock-settable, moveBps ∈ [1, 50]): multiplier k when a move strictly larger than moveBps is at most W s old (judged by `lastMove.timestamp`, not the price's age) **and** the swap trades in its direction (up-move → ETH buys = `zeroForOne == false`) | Truth-table tests for all direction × age cases; fuzz on W, k; **gas: `multiplier()` ≤ 5.5k in-cap cold (trigger budget)**, asserted by a `CallOutGasBase` instance (`test_gas_beforeSwap_trigger`) **Status: done.** |
| B2 | `GapTrigger` (δ, k): signed pool-vs-oracle deviation minus base fee > δ → k | Matches `d − fee` definition from Step 4 on fixture swaps (differential vs Python) **Status: done.** |
| B3 | `CounterMoveDiscount` (off by default; discount ∈ [0.8, 1.0], default 1.0) and `CompositeTrigger` (max firing surcharge k, else discount, else 1x; never discounts a surcharged swap) | Unit tests; disabled by default; fuzz: composite == each single-rule contract when only that rule is enabled; **gas: every contract ≤ 5.5k in-cap cold, CompositeTrigger with all rules on** **Status: done.** |
| B4 | Fee clamp library: baseFee × m within [minFee, maxFee] ≤ v4 max LP fee | Fuzz: never exceeds bounds **Status: done.** |
 
**Prompt (B1):**
> Implement TimeWindowTrigger per IToxicityTrigger: returns multiplier k (fixed-point) when oracle.lastMove is within W seconds, |size| ≥ moveBps, and the swap trades in the move's direction (token0 = ETH: after an up-move ETH buys are zeroForOne == false; after a down-move ETH sells are zeroForOne == true); otherwise 1. Pure/view, bounded gas, no external calls except the passed oracle state. Exhaustive truth-table tests and fuzzing over W, k, ages and directions.
 
### Lane C — Math and risk engine
| ID | Task | Acceptance |
|---|---|---|
| C1 | `LPMath` library: amounts, value, Δ, Γ, cash gamma for a range (port of `test/reference/lp_math.py`) using v4 `TickMath`/`SqrtPriceMath` | Every `reference` value in `test/fixtures/vectors.json` within 0.1% (the `readme` values are rounded; compare to `reference`); differential fuzz vs `test/reference/lp_math.py` via `ffi` **Status: done.** |
| C2 | `RiskEngine` (on-chain, cheap, separate contract; wired by a one-time admin `bind(hook, strategyManager, hedgeReporter)` that also writes non-zero storage sentinels, IRiskEngine unchanged; `oracleAlertAge` has no fixed range: once bound, its setter and `bind` itself require `oracleAlertAge < hook.config().maxOracleAge`, before bind only `> 0`): flagged/unflagged volume and fee accumulators, oracle-age stats, Δ_book from the pushed position; `recordSwap` returns exactly 192 bytes; storage writes fit the `riskGas` budget (kill flags live in the Guardian, F4). **σ_fee, σ_1h and r are computed off-chain by the monitor (G4)** | Unit tests; afterSwap gas within budget; **gas: `recordSwap` ≤ 40k caller-side and ≤ 36.5k in-cap, cold, worst case (packed storage, no loops)**, asserted by a `CallOutGasBase` instance overriding `_risk()` (`test_gas_afterSwap_recordSwap`); **bind tests:** bind twice reverts, zero address reverts, bind after the admin has renounced to the timelock reverts, and the first swap after bind stays within the 36.5k in-cap budget (`test_gas_afterSwap_recordSwapFirstAfterBind`) **Status: done.** |
| C3 | Hedge-band logic: emit `HedgeIntent` when \|gap\| > band, gap = Δ_book + hedgePosition (signed, short < 0; `CuratedTypes.HedgeIntent`) | Unit tests incl. re-centre coupling **Status: done.** |
 
**Prompt (C1):**
> Port test/reference/lp_math.py to a Solidity library LPMath using v4-core TickMath and SqrtPriceMath: token amounts, position value, Delta, Gamma and cash gamma for a range at a given price. Load test/fixtures/vectors.json and match every `reference` value within 0.1%; add a differential fuzz test against test/reference/lp_math.py through forge ffi (replay profile).
 
### Lane D — Hook
| ID | Task | Acceptance |
|---|---|---|
| D1 | `CuratedHook` skeleton on OpenZeppelin `BaseHook`; v1 permissions; `beforeInitialize` checks: **admin-only** (`DEFAULT_ADMIN_ROLE`), the **whole PoolKey** equals the constructor's (native ETH, USDC, dynamic fee, 60, this), registered strategy, one pool | Rejects non-conforming pools: non-admin sender, each wrong key field (incl. static fee and each currency), second initialize after binding reverts for everyone incl. the timelock, the deployer's initialize after the admin handover reverts; the timelock may initialize a still-unbound hook (recovery path). Tests: `test_init_revertsForNonAdmin`, `test_init_revertsForDeployerAfterHandover`, `test_init_timelockCanInitUnboundHook`, `test_init_revertsAfterBound_forEveryoneInclTimelock`, `test_init_revertsForEachWrongKeyField` **Status: done.** |
| D2 | Liquidity gate: `beforeAdd/RemoveLiquidity` revert unless `sender == StrategyManager` | Tests: third party reverts; strategy succeeds via unlock callback **Status: done.** |
| D3 | `beforeSwap` pricing through **`SafeCall.staticcallExact`** to oracle (192 B) and trigger (32 B) (ARCHITECTURE §5) | Fail-open tests for every `FailureModes` mode incl. returnbomb, plus no-code targets, invalid decoded values and stale oracle: base fee, swap succeeds; swap with too little gas reverts `SafeCall__InsufficientGas`; gas tests `test_gas_beforeSwap_<case>` in `.gas-snapshot`; concrete `CallOutGasBase` with the real A1/B1/C2 contracts: all four targets pass (spend ≤ 60k, margin ≤ 120k at caps 2× measured); in both concrete instances (B1 trigger and CompositeTrigger) `test_gas_afterSwap_callOutsTotal` runs with the real A1 oracle, the trigger and the bound C2 RiskEngine (no skip; owner 2026-12-03), the trigger fed the real oracle's returned state, ≤ 60k spent and ≤ 120k margin, numbers in the report; oracle ts up to 5 s ahead counts as age 0 and `block.timestamp − ts` is never computed when ts > `block.timestamp` (tests ts = now+1 … now+5 valid, now+6 → `ORACLE_FAILED`); every `beforeSwap` path (fail-open and paused included) writes all transient values (test: two swaps in one transaction, the first surcharged, the second with a failed oracle read: the second afterSwap sees base-fee values) **Status: done.** |
| D4 | `afterSwap` accounting (fail-open via `SafeCall.callExact`, 192 B): classify swap, update RiskEngine accumulators, emit `SwapClassified`, `HedgeIntent`, `OutOfRange`, `Alert` | Event tests; no revert paths reachable by users except insufficient gas; gas tests `test_gas_afterSwap_<case>`, **including the path that emits `HedgeIntentRaised`** (`test_gas_afterSwap_hedgeIntent`); `test_gas_afterSwap_callOutsTotal` passes with the real contracts; gas budget documented **Status: done.** |
| D5 | Parameter setters behind roles/timelock with bounds (k ≤ 2.0, W ∈ allowed set, trigger swap, gas caps; `setConfig` requires `oracleAlertAge < maxOracleAge`; tests assert heartbeat (300 s) < `oracleAlertAge` and RiskEngine's `oracleAlertAge` == the hook's); default gas caps = ≈ 2× the measured in-cap costs from the `CallOutGasBase` instances, Σ caps ≤ 96k; **oracle cap = 2× the measured worst case (A3: 2 × 5,386 ≈ 10.8k; owner 2026-12-03), set in D4/D5 with the other caps, and the margin tests (`test/gas/CallOutGas.t.sol`) updated to the final caps**; **Owner, 2026-12-03:** pack the hook config (internal, no interface change): values never changed after deployment are immutable (baseFee, poolKey); timelock-settable values packed so one swap reads at most 2–3 slots, grouped by read pattern; setters keep bounds and events; `maxOracleAge` ∈ [`oracleAlertAge` + 1, 900 s]; default caps 2× the max measured in-cap (oracle 10,800, trigger 10,200, risk 56,100); report the hook's own gas before/after and the per-swap total over the no-op hook; `test_gas_*` asserts the hook's own work ≤ 35,000 gas (or ≈ 1.1× measured if well under; D4 measured 42,880 unpacked) | Access-control tests; setter rejects caps whose integrator margin (`GasBudget.integratorMargin`) exceeds 120k; README integrator margin updated with the final caps |
 
**Prompt (D3):**
> Implement CuratedHook._beforeSwap on OpenZeppelin BaseHook: read IPriceOracle through SafeCall.staticcallExact (192 bytes); if stale beyond maxOracleAge, or the decoded values are invalid, return the base fee; otherwise call trigger.multiplier(...) through SafeCall.staticcallExact (32 bytes), cap m at maxMultiplierWad, clamp baseFee × m to [minFee, maxFee], and return fee | OVERRIDE_FEE_FLAG; on any failure return the base fee. A dependency must never make a user swap revert. Tests: normal, surcharged (both directions), stale oracle, and every FailureModes mode on oracle and trigger.
 
### Lane E — Strategy and vaults
| ID | Task | Acceptance |
|---|---|---|
| E1 | `StrategyManager`: owns positions; add/remove via `unlockCallback`; single active range; NAV at oracle price with staleness guard (360 s) and pool-vs-oracle deviation guard (bound set here, from replay data) | Tests: only path to add/remove; NAV correct vs LPMath; **the first liquidity add at a pool price outside the pool-vs-oracle guard reverts** (init front-run, T25); **held update (owner, 2026-12-03, A4):** `totalNav()` (so deposit and withdraw) reverts `StrategyManager__OracleStale()` while `oracle.heldSince() != 0`, an automatic price-safety revert no role can trigger; minimum interval between re-centres and between pulls, timelock-settable and bounded (owner, F1; lands with E2/E4) `revokeKeeper(address)` callable by GUARDIAN_ROLE (the Guardian contract), revoke-only (owner, F1). |
| E2 | `RangePolicy` method A: remove → external swap (adapter interface, slippage bound) → re-add centred; hysteresis (edgeBuffer, T_edge) | Re-centre tests incl. out-of-range positions (e.g. 3,500–4,000 band with price 1,670) |
| E3 | `RangePolicy` method B (one-sided re-centre) behind a flag | Tests; off by default |
| E4 | Fallback pull/restore (hold tokens in strategy); gated by guardian/kill state | Tests: pull → restore round trip conserves value minus costs |
| E5 | `CuratedVault` on OZ ERC4626 (USDC asset), Market-neutral only; **haircut h = oracle deviation band (10 bps)**: deposits at NAV·(1 + h), withdrawals and queued redemptions at NAV·(1 − h); sync USDC deposits; instant withdrawals from a USDC buffer (target 15% of NAV, held by the strategy); FIFO queue (`requestRedeem` → keeper `processQueue` → `claim`) when the buffer is short; **`maxQueueDelay`** (default 24 h; overdue head → `processQueue` open to anyone); deposit cap; seeded dead shares | Invariant: vault NAV = strategy NAV; queued shares locked; rounding favors the vault; buffer never negative; `maxWithdraw`/`maxRedeem` never exceed what the buffer can pay now (ERC-4626 compliant); a donation to the pool (ungated, threat T26) can't skew NAV per share against later depositors (`test_donate_cannotSkewNavPerShare`) `revokeKeeper(address)` callable by GUARDIAN_ROLE, revoke-only (owner, F1). **maxQueueDelay ≤ 24 h** (owner, F2 2026-12-03): a fixed bound in the vault setter (`*ParameterOutOfBounds` above it, no cross-contract read of the timelock), with a test at 24 h and 24 h + 1 s. |
| E6 | Hedge accounting from `IHedgeReporter` (signed reports incl. venue margin balance and cumulative deposits/withdrawals; bounded equity/position updates) and **venue margin transfers** (`sendMarginToVenue` / `returnMarginFromVenue`, capped; margin in transit in NAV). No on-chain Reserve in v1 | Tests: bounds reject outliers; cumulative counters never decrease; NAV counts in-transit USDC exactly once |
| E7 | Deposit deployment: batch idle USDC into the position at re-centre (external swap for the ETH side, slippage-bounded); top up the buffer from position on withdrawals | Tests: buffer stays within target band after deposits/withdrawals |
 
**Prompt (E5):**
> Implement CuratedVault on OpenZeppelin ERC4626 (asset USDC), one Market-neutral class over the StrategyManager. NAV = LP position + idle tokens at the oracle price + hedge equity (bounded, keeper-reported) − accrued costs. Deposits: synchronous, USDC only, subject to a cap. Withdrawals: instant while an idle USDC buffer (target 15% of NAV, configurable 10–20%) covers them; otherwise requestRedeem(shares) locks shares in a FIFO queue, the keeper reduces hedge and position and calls processQueue(), and users claim() USDC. No ERC-7540/7575/6909 in v1. Seed dead shares against inflation. Invariant tests: vault NAV equals strategy NAV; queued shares cannot be transferred or redeemed twice; rounding always favors the vault; the buffer never goes negative.
 
### Lane F — Governance and safety
| ID | Task | Acceptance |
|---|---|---|
| F1 | Roles (OZ AccessControl): admin (timelock), guardian, keeper roles, oracle signers | Role matrix in `design/roles.md`; tests **Status: done.** Owner decisions 2026-12-03 (design/roles.md, design/changes/F1.md): only the Guardian contract holds GUARDIAN_ROLE on targets; flag provenance (multisig clears monitor-set flags, multisig-set flags and exit need the timelock); only the multisig enters exit mode; one KEEPER_ROLE, multisig revoke-only (`revokeKeeper`); withdrawals never role-pausable. **Status: done.** |
| F2 | TimelockController wiring; parameter bounds enforced in code | Tests: no bypass **Owner (F1, 2026-12-03):** F2 proposes the timelock values (delay, proposers, executors, cancellers) for the owner, designed so monitor-set pauses clear fast via the multisig; only parameter changes and multisig-set flags wait. **Owner decisions (2026-12-03, coord F2 escalation):** minDelay 48 h, bounded in code to [48 h, 14 d] by a thin `CuratedTimelock` subclass of OZ TimelockController (constructor and `updateDelay`), so delay ≥ maxQueueDelay + 24 h at every allowed setting; tests: constructor and `updateDelay` revert outside [48 h, 14 d]. Proposers: the governance multisig (signers and threshold separate from the guardian multisig); executors: the governance multisig only; cancellers: the governance multisig + the guardian multisig (veto); timelock self-administered (admin = address(0)). No revoke-only signer path in v1 (§6). Recorded in design/roles.md (lane F) and the threat model (T2, T29). **Status: done.** **Status: done.** Bounds fuzz covers every bounded setter on main; D5 setters (lane F follow-up after D5) and E/F3 setters are covered by their tasks with `TimelockOps`. |
| F3 | Guardian: risk-reducing only, applied to hook/strategy/vault in the same transaction as the flag change | Tests: provenance rules (owner, F1): the monitor relaxes nothing and never enters exit; the multisig clears monitor-set flags without the timelock; multisig-set flags and exit mode relax only through the timelock; `setBy(flag)` reports provenance; `revokeKeeper` revokes on strategy and vault and never grants |
| F4 | **Independent flags** (`surchargeMode` {normal, reduced, off}, `fallbackActive`, `depositsPaused`, `exitMode`), each with its Route v1 §5 trigger (ARCHITECTURE §11) | Tests: each flag changes only its own target; tighten/relax direction rules; exit pulls, blocks restore, pauses deposits |
 
### Lane G — Off-chain keepers (TypeScript or Python; choose one)
| ID | Task | Acceptance |
|---|---|---|
| G1 | Oracle updater: computes price (ETHUSDT ÷ smoothed USDCUSDT) and lastMove (ceil `sizeBps`) from 1 s data with the shared `reference.py`; pushes on **signal, deviation (> 10 bps, price only) and heartbeat (300 s)** via `PushPolicy`; EIP-712 typed data per the design note; **replay mode** reads Binance files | Reproduces research c1 bit-for-bit on the fixture days; local digest = on-chain `hashUpdate`; pushes/day by reason, max \|Δp\| between pushes and cost/day reported with the deviation push included; **replay reads only the needed day at read time (streaming / predicate pushdown; never load the full file and filter), peak memory reported per day** **Status: done.** |
| G2 | Range keeper: watches `OutOfRange`/tick; calls re-centre **Resumes at integration (owner, 2026-12-03).** | Works on Anvil |
| G3 | Hedge keeper: consumes `HedgeIntentRaised`; **paper venue** simulating Hyperliquid fills (taker 4.5 bps, hourly funding); reports position, equity, margin balance and cumulative transfers; moves margin strategy ↔ venue; for queued withdrawals reduces hedge first, then triggers position reduction and `processQueue()` within `maxQueueDelay` **Resumes at integration (owner, 2026-12-03).** | P&L matches research hedge model on fixture; queue processed in order and on time; margin in transit reconciles |
| G4 | Monitor: σ_1h, σ_fee,24h, r (fallback trigger), markouts, kept share of flagged volume, kill criteria → guardian tighten calls (one per flag); overdue-queue alerts; feed-outage alert for 1 s ETHUSDT gaps > 60 s; alert when the updater's `MOVE_BPS` ≠ the trigger's `moveBps` (owner, 2026-12-03) **Resumes at integration (owner, 2026-12-03).**; alert on `UpdateHeld` and while `heldSince != 0` (A4); the G1 keeper treats `update() == false` as held and keeps resubmitting (A4 follow-up, resumes with G at integration) | Matches research metrics on fixture **Owner (F1, 2026-12-03):** alert on any RoleGranted/RoleRevoked for DEFAULT_ADMIN, GUARDIAN and KEEPER roles, on `KeeperRevoked`, and when a keeper address acts outside its job. |
 
### Lane H — Replay data pipeline
| ID | Task | Acceptance |
|---|---|---|
| H1 | Exporter: Parquet (swaps, Binance 1 s) → compact replay fixtures (per day/week): ordered events {ts, block, kind: oracleUpdate|swap, fields}; a **manifest** records the source data paths with checksums and the push settings (signal, deviation, heartbeat). **Final brief (owner, 2026-12-03; supersedes earlier answers):** package `replay/exporter/`, imports G1's reference and PushPolicy (no reimplementation); Base 0.30% only; days 2026-09-22, 2026-11-21 (Saturday), week 2026-11-16 → 2026-11-22, and 2026-11-05 (block-time switch); block-time segments (2 s → 0.2 s on 2026-11-05) fitted from the data, every swap checked, switch block flagged in the manifest, no public-node calls; oracle updates from G1's PushPolicy (signal, deviation ~10 bps, heartbeat 300 s, sizeBps capped at 65,535 with alert) placed at the first block with timestamp ≥ Binance time + keeper latency (default 1 s; also 0 s and 2 s); tie rule within a second configurable, default swaps before the update unless latency = 0 (0.2 s blocks: block-within-second position where available); push state carries across days; one events-<day>.jsonl.gz per day, byte-identical, plus plain JSON chunks for H2; full history outside the repo (configurable), only a < 200 KB fixture under `test/fixtures/replay/` (G1's CI hour); manifest with source paths/sizes/sha256, push settings, latency, tie rule, segments, and per day weekday + Saturday flag, gap counts, output sha256/size, bytes scanned, peak memory; one forward pass in fixed-size batches, one day per process for real runs; pytest in the Keepers (pytest) job, pyarrow pinned as G1 | Deterministic; checksum; sizes reported; **reads only the needed day at read time (streaming, never the full file then filter), peak memory reported per day** (I3 replays the full history) **Status: done.** **Status: done.** |
| H2 | Forge replay harness (`replay/forge/`, compiled only by the `replay` profile; was `test/replay/`): loads a fixture chunk (`vm.readFile` + `vm.parseJson`, or binary via `ffi`), warps time, pushes oracle updates, executes swaps with historical amounts and directions against the hooked pool | Runs one day in CI-sized time **Integrator (H1 review, 2026-12-03):** the JSON chunks are not committed; H2 regenerates them deterministically from the committed `events-*.jsonl.gz` with `--json-chunk`. Once A4 lands, the real PriceOracle holds updates beyond the recovery bound: H2 records held updates (`UpdateHeld`, `heldSince`) and counts them per day (H1 does not mirror `maxChangeBps`). **Owner (2026-12-03):** (1) the committed CI hour contains surcharge events in both directions; if G1's hour doesn't, use an hour from 2026-11-21 that does, within the 200 KB fixture limit. (2) Keeper latency from the H1 events is a replay parameter (default 1 s; 0 and 2 s supported), recorded in the output. (3) The composite-trigger option runs with the GapTrigger disabled unless a pre-registered δ is approved; any other δ is labelled exploratory in the output. **Status: done.** **Status: done** (held updates are counted from `update()` returning false; reading `UpdateHeld`/`heldSince` is H2b). |
| H2b | Replay: after A4 merges, read `UpdateHeld` and `heldSince()` from the real PriceOracle and count held updates and held time per day in `summary.json` | Test on a crash-like synthetic hour where the A4 bound holds an update; counts match the bool returns |
| H3 | Anvil replay driver: starts Anvil (matching hardfork), deploys stack, streams fixtures with `evm_setNextBlockTimestamp` / `anvil_mine`, keepers in replay mode | Runs one week end to end |
| H4 | Reconciliation: compare hook outputs (fees by flow class flagged/unflagged, flagged share, LP P&L per $10K/day, hedge P&L) against the Python backtest for the same window | Within agreed tolerance (e.g. fees ±1%, P&L ±5%); discrepancies explained; 2026-11-21 is a Saturday and is never used alone for conclusions on elasticity |
 
**Prompt (H2):**
> Build a Forge replay harness: read a fixture chunk of ordered events (oracle updates and historical swaps with timestamp, direction and amount), vm.warp to each timestamp, push signed oracle updates through the oracle, and execute each swap through the swap router against the hooked pool. Record per-swap fee charged, flagged flag, and post-swap price. Make chunk size configurable and keep a one-day replay within CI time limits.
 
---
 
## 4. Phase 2 — Integration (sequential, after lanes)
 
| ID | Task | Depends on | Acceptance |
|---|---|---|---|
| I1 | Full-system integration tests in Forge: USDC deposit → deployment at re-centre → surcharged and normal swaps → hedge intents → instant withdrawal from buffer → queued withdrawal processed by keeper | A–F | All flows from `design/sequences.md` covered |
| I2 | Anvil E2E: deploy script (`script/Deploy.s.sol`), keepers live against Anvil, scripted scenario; the script calls `RiskEngine.bind(hook, strategyManager, hedgeReporter)` and **asserts it succeeded** (bound addresses read back) **before** renouncing the deployer's admin to the timelock, all in one script, in the order deploy → initialize → bind RiskEngine → assert everything → renounce; the deploy script and every parameter-change script assert heartbeat < `oracleAlertAge` < `maxOracleAge`, RiskEngine's `oracleAlertAge` == the hook's, and the updater's `MOVE_BPS` == the trigger's `moveBps`; **timestamp skew (owner, 2026-12-03):** measure on Base the gap between the keeper's signed timestamp (NTP-synced clock) and `block.timestamp` at inclusion (p50 / p99) and the rejection rate under the +1 s `maxFutureDrift` rule, with plain transactions carrying the signed timestamp (no contract deployment: the no-deployment rule stays absolute until D5's bounds are merged), sent through the same RPC and priority-fee policy as the production keeper, for ≥ 24 h including a volatile period; if honest pushes are rejected, raise `maxFutureDrift` to 2 s through the timelock (A1 bound ≤ 5 s), not by changing code, and not ahead of the data | I1, G **Precondition (owner): no deployment, testnet included, until D5's setter bounds are merged.** | One command spins up and runs the scenario; a deploy where bind fails or is skipped aborts before the renounce; the I2 report gives p50/p99 of (`block.timestamp` − signed ts), inclusion latency, and the share of pushes that would fail the +1 s rule and the 60 s `maxUpdateAge` rule, and records the `maxFutureDrift` in force The script also asserts a single DEFAULT_ADMIN holder (the timelock) and that only the Guardian contract holds GUARDIAN_ROLE on hook, strategy and vault (owner, F1; `RoleMatrix`). |
| I3 | Historical replay: 1 day → 1 week → 1 month → full Base 0.30% test period; reconciliation (H4) per window | I2, H | Reconciles with Route v1 numbers committed as `test/fixtures/route_v1_targets.json`; report `design/replay_reconciliation.md` |
| I4 | Invariants & adversarial: stateful fuzzing (handlers for swaps, deposits, withdraws, re-centre, oracle updates); attack tests (oracle stale/race, waiting out W, sandwich re-centre, NAV manipulation, keeper failure) | I1 | Invariants hold; each threat in `design/threat_model.md` has a test |
| I5 | Security & gas: slither + `forge lint` clean or triaged (Aderyn is retired); gas snapshots; `beforeSwap`/`afterSwap` gas budget documented; swap-path targets re-measured on the target chain (spend ≤ 60k, margin ≤ 120k, `recordSwap` ≤ 40k); integrator gas margin (README) confirmed | I4 | Report `design/security_gas.md` |
| I6 | Release candidate: parameter file from research gates (trigger default, k, cap), deployment runbook, pilot config; **pre-deployment hardfork check** of the target chain (if Osaka isn't confirmed, rebuild with `evm_version = "prague"` and re-run all tests) | I3, I5, research gates | Tagged `v1.0.0-rc1` |
 
---
 
## 5. Parallelization plan (suggested sessions)
 
| Session | Tasks | Can start when |
|---|---|---|
| 1 | T0.1 → T0.2 → T0.3 | now |
| 2 | Lane A (A1–A3) | T0.3 |
| 3 | Lane B (B1–B4) | T0.3 |
| 4 | Lane C (C1–C3) | T0.3 |
| 5 | Lane D (D1–D5) | T0.3 (uses mocks of A/B/C) |
| 6 | Lane E (E1–E7) | T0.3 |
| 7 | Lane F (F1–F4) | T0.3 |
| 8 | Lane G (G1–G4) | T0.2 (events/ABIs) |
| 9 | Lane H (H1, H2, H3) | T0.3 (H1 can start at T0.1) |
| 10 | I1 → I6 | lanes merged |
 
Merge order into `main`: C → B → A → F → D → E → G/H → integration.
 
---
 
## 6. Deferred to v1.1+ (do not build in v1)
 
Yield class (unhedged) · ERC-7540 async + ERC-7887 cancel · ERC-7575 ETH entry · ERC-6909 internal claims in the PoolManager · in-kind redemption · revoke-only oracle-signer path (owner, F2). Each has an adoption trigger in ARCHITECTURE §9.
 
---
 
## 7. Global prompt header (prepend to every task prompt)
 
> You are working on the Curated Liquidity Hook. Requirements: ARCHITECTURE.md v1.4, design/ (interface_map, sequences, threat_model), research/curated_route_v1.md (local). Toolchain: Foundry v1.10.1 (pinned), Soldeer (no submodules), latest stable Solidity for our contracts (exact pragma), OpenZeppelin uniswap-hooks BaseHook and OpenZeppelin Contracts. Code against the frozen interfaces in src/interfaces and the mocks in test/mocks; never edit src/interfaces (tagged v1-frozen), ARCHITECTURE.md, BACKLOG.md or CHANGELOG.md; if an interface change is needed, stop and write design/changes/<task-id>.md. Every hook call-out goes through src/libraries/SafeCall.sol. Work on branch lane-<X>/<task-id>. Deliver code, NatSpec, unit + fuzz tests (and invariants where state accumulates), and a changelog line in changes/<task-id>.md. Hook-callback gas tests are named test_gas_<callback>_<case>. Stop and report if a requirement is ambiguous instead of guessing. Session rules and the report format: CLAUDE.md.
 