# E2-size: StrategyManager vs the EIP-170 code-size limit (design note)

Status: **decided: option A (integrator ANSWER, 2026-12-03).** External libraries over one shared state struct. Custody, `unlockCallback`, the liquidity path and NAV stay inline in StrategyManager. The E1 state refactor is E2's first commit, together with the size test (runtime ≤ 23,500 B). There is no interface change (`IStrategyManager` v1-frozen as is), so no escalation was needed.

## Measurements (`forge build --sizes`, default profile, 2026-12-03)

| Build | StrategyManager runtime | Margin to 24,576 |
|---|---|---|
| E1 alone, `lane-E/E1-strategy` f19aa6f (on main 6e424ca) | 15,381 B | 9,195 B |
| E1 + demo E2-lite, `demo/E2-lite` (24b3b74) | 28,600 B | −4,024 B |
| E1 + demo E2-lite + `StrategyMath` external library, `demo/E2-lite-size` 6d9fee1 | 23,355 B (+ library 7,659 B) | 1,221 B |

The demo adds `recentre`, `deployIdle`, the adapter swaps, the empty-pool reprice, `targetRange`/`shouldRecentre` and the reentrancy guard. That's about 8.0 KB on top of E1, even with its math in the library. The rest of the 13.2 KB increase was TickMath (`getTickAtSqrtPrice`), LiquidityAmounts and the sizing math.

## Estimate for the production contract

The estimates come from the demo's increments (one keeper flow with a swap and a liquidity change ≈ 2–3 KB), with no code written yet.

| Task | Adds | Estimate |
|---|---|---|
| E2 (full) | edge dwell + `pokeEdge`, minimum interval, method B (one-sided band), final bounds | +1.5–2.5 KB |
| E4 | `pull`, `restore` (reuses the re-centre add), `setFallbackActive` with the F1 provenance rules, `setExitMode`, minimum interval between pulls | +2–3 KB |
| E5/E7 | `reducePosition` (partial remove + ETH → USDC swap), batching | +1.5–2 KB |
| E6 | `sendMarginToVenue` / `returnMarginFromVenue`, venue address, cap, cumulative counters, hedge equity and `marginInTransit` in NAV from HedgeReport | +2.5–3.5 KB |
| Stubs replaced | the `NotImplemented` bodies go away | −0.3 KB |

**The total is about 31–34 KB with the current `StrategyMath` split, so the production contract won't fit.** The limit and the margin (≥ 1 KB) need about 9 KB more to move out of the deployed StrategyManager.

## Options

**A. Storage-pointer external libraries (recommended).** All of StrategyManager's state goes into one `StrategyState` struct, kept at a single storage location. Each feature group becomes an external library whose public functions take `StrategyState storage s`. A public library function with a storage argument runs by DELEGATECALL in the StrategyManager's context: `msg.sender`, the balances, the PoolManager unlock and `unlockCallback`, and the event emitter are all the StrategyManager's. StrategyManager keeps:
- the interface functions, each one line that checks the role or `nonReentrant` and calls the library;
- custody, `unlockCallback`, the liquidity path (`_addLiquidity` / `_removeLiquidity` / `_modify`) and NAV.

The groups:
- `RecentreLib`: E2, plus `deployIdle` and `reducePosition`;
- `FallbackLib`: E4;
- `MarginLib`: E6;
- `StrategyMath`: pure, as now.

Projected size: StrategyManager ≈ 14–17 KB, each library < 10 KB.
- For: no interface change, no proxy and no new trusted address (libraries are immutable linked code with no state of their own). No inline assembly. The compiler checks the storage layout, because the struct is shared.
- Against:
  - The deploy deploys and links 3–4 libraries; forge script does it automatically.
  - Each keeper call costs about 2.6k gas more (one cold DELEGATECALL). `nav()` / `totalNav()` stay inline, so vault deposits and withdrawals pay nothing.
  - Coverage reports library lines separately.
  - Events and errors are emitted as `IStrategyManager.X` from library code (Solidity ≥ 0.8.22 supports this).
- Work: an E1 refactor (state into the struct; no behaviour change, same tests) as the first commit of E2. Each later task (E4, E5/E7, E6) adds its own library.

**B. Separate module contracts** (e.g. a `HedgeMarginModule` holding E6, or a `RecentreModule`) with their own address and a role on the StrategyManager. The keeper and the vault would call the module. This changes who calls what in `IStrategyManager` and ARCHITECTURE §3/§10, so it **needs an interface change** (design note + re-tag). It also adds a contract that can move custody funds, a new trust edge for the threat model. Not recommended.

**C. A delegatecall module behind one-line forwarders** (an immutable `RecentreModule` address; `function recentre(...) external { _delegate(); }`). This is the same mechanism as A, but the storage layout is coupled by convention rather than checked by the compiler, and the module address is a constructor argument the timelock must verify. A is the safer form of it.

**D. Compiler settings only.** The integrator measured that `optimizer_runs = 1` and `via_ir = false` don't change the size. Dropping NatSpec or custom-error data doesn't change runtime bytecode much. Not enough for ~9 KB.

## Recommendation

**Option A.** E2 starts with the refactor commit: the state struct plus `RecentreLib`, `StrategyMath` already exists. E4, E5/E7 and E6 each add their library in their own task. Each task report gives `forge build --sizes`, and a size test (`test_size_strategyManagerUnderLimit`, `vm.getDeployedCode` length ≤ 23,500) keeps the margin enforced in CI. No new task is needed; the refactor goes into E2's scope (≈ 0.5 day).

Decision (integrator ANSWER, 2026-12-03): **A**. B was not chosen, so no interface change is needed.

## Measured after E2 (2026-12-04)

| Contract | Runtime |
|---|---|
| StrategyManager (E1 + full E2, incl. the CHANGES reentrancy fix) | 20,210 B (budget 23,500; EIP-170 margin 4,366) |
| RecentreLib (linked; links StrategyMath) | 7,175 B |
| StrategyMath (linked) | 7,721 B |

**Correction to the estimate above.** E1's 15,381 B did not include the add/remove path. Only the test harness called `_addLiquidity` / `_removeLiquidity` / `_modify`, so the production build dropped them as dead code. E2 is the first production caller, and that path accounts for most of `recentre`'s ≈ 4.2 KB. E4 `pull` / `restore` and E7 `deployIdle` reuse it, so their StrategyManager-side cost is the orchestration only (≈ 0.8–1.5 KB each if kept thin).

**NAV math in StrategyMath.** `positionValue` and `deviationBps` are now StrategyMath calls, which saves 1.8 KB. `nav()` / `totalNav()`, the oracle checks, the deviation guard and the fee read stay in StrategyManager. Cost: `totalNav()` with a position goes from 89,158 to 93,572 gas warm (+4.4k, ≈ 5 %) per deposit or withdrawal pricing. Reverting it gives StrategyManager 21,844 B.

**Remaining headroom.** About 3.4 KB to the 23,500 budget. E4, E5/E7 and E6 should keep their StrategyManager side to one-line wrappers, with the flows in their own libraries (FallbackLib, MarginLib) and the E7 deploy flow in RecentreLib.
