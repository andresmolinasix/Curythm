# Review checklist (integrator)

Owner: integrator. Lanes read it; only the integrator edits it.
Apply it to every lane report and every PR. If an item fails, reply CHANGES with numbered items.
If an item is in "Escalate", stop and ask the user.

## 1. Every PR

- [ ] Branch is rebased on current `main`.
- [ ] Scope: only the lane's own files changed. Integrator-owned files (`CLAUDE.md`, `README.md`, `ARCHITECTURE.md`, `BACKLOG.md`, `foundry.toml`, `.github/**`, `src/interfaces/**`, `design/**`, `.gas-snapshot`) changed only with a reason stated in the report, and reviewed as a separate change.
- [ ] No interface change against `v1-frozen` without an accepted note in `design/changes/`.
- [ ] Local checks pass: default and ci profiles, `forge fmt --check`, Slither (no high), coverage ≥ 90% lines on `src/`; `diff` profile if the PR touches maths.
- [ ] Any test that asserts a gas number starts with `test_gas` (the coverage build has no optimizer).
- [ ] Gas reported as exact numbers with the optimizer on, against the budgets in §3.
- [ ] Coverage false negatives are listed in the report. Hook, vault and oracle code is never restructured just to satisfy the coverage tool.
- [ ] Deviations from BACKLOG are listed. If the deviation follows ARCHITECTURE or the research, fix BACKLOG. Otherwise it needs a design note.
- [ ] Commit messages have no co-author trailer.
- [ ] Merge order respected: C → B → A → F → D → E → G/H.

## 2. Domain rules (the research and ARCHITECTURE are the authority)

Signal and oracle
- [ ] Move = ETHUSDT 1 s return. Trigger fires on strict `size > moveBps`, age ≤ W (inclusive).
- [ ] `sizeBps = ceil(|r| in bps)`, so that `ceil(r) > m` ⇔ `r > m` for whole-number m.
- [ ] Direction +1 = ETH up in USD terms. An up-move surcharges ETH buys (`zeroForOne == false`); token0 = ETH.
- [ ] Reference price = ETHUSDT ÷ smoothed USDCUSDT (Binance only, proposal 001).
- [ ] The keeper and the replay share one code path for the signal and the reference price.
- [ ] Oracle: push when the signal fires, on a > 10 bps price deviation (price only, lastMove unchanged), plus a 5–10 min heartbeat (300 s). Price and NAV staleness 360 s; the trigger judges lastMove by its own age vs W. maxChangeBps 150 with a recovery path. Timestamps strictly increasing. Reject timestamps more than ~1 s ahead of `block.timestamp`. State packed in ≤ 2 slots.
- [ ] Keeper permissions are role-based (an authorized-keeper role), never tied to one address in code.

Swap path
- [ ] Fails open: an oracle, trigger or RiskEngine failure gives the base fee and never reverts the swap. The only revert is the min-gas check (T22).
- [ ] The trigger never reverts for any input.
- [ ] No loops and no book-level functions in `beforeSwap` / `afterSwap` / `recordSwap`.

Maths
- [ ] Amounts, values and `liquidityFromValue` round down (in favour of the vault).
- [ ] Risk outputs (Δ, Γ, cash gamma, strip bucket weights) round toward the larger magnitude (overstate risk). Costs round up (lvrRate: overstate the cost). sigmaFee (a fee metric) rounds down.
- [ ] Deposits and withdrawals carry the haircut h = deviation band (ARCHITECTURE §9).
- [ ] LPMath reuses v4-core `TickMath` / `SqrtPriceMath` / `FullMath` where they cover the need. Library functions are `internal`.

Governance
- [ ] Parameter changes go through the timelock role, have bounds, and emit an event.

## 3. Gas budgets (ARCHITECTURE §12)

| Item | Measured | Cap |
|---|---|---|
| Oracle `read()` | ≤ 6k | 12k |
| Trigger `multiplier()` | ≤ 5.5k | 11k |
| RiskEngine `recordSwap` | ≤ 36.5k (≤ 40k from caller) | 73k |
| Total spent per swap (incl. SafeCall ~10.6k) | ≤ 60k | — |
| Required integrator margin | ≤ 120k | — |

If one item goes over, another must shrink, or the target changes through a design note (escalate).

## 4. Escalate to the user (stop and wait)

- A change to ARCHITECTURE parameters, interfaces, the threat model, or any economic rule (fee, W, k, moveBps, bands, buffer).
- A new design note, or accepting one.
- The research and ARCHITECTURE disagree.
- Reallocating gas budgets.
- Roles, permissions, custody of funds, or deployment.
- Anything irreversible: force-push to `main`, rewriting pushed history, deleting or moving tags or branches.
- The same issue has gone back and forth 3 times with a lane.
