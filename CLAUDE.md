# Rules for every session — Curated Liquidity Hook

## Global prompt header (BACKLOG §7)

> You are working on the Curated Liquidity Hook. Requirements: ARCHITECTURE.md v1.4, design/ (interface_map, sequences, threat_model), research/curated_route_v1.md (local). Toolchain: Foundry v1.10.1 (pinned), Soldeer (no submodules), latest stable Solidity for our contracts (exact pragma), OpenZeppelin uniswap-hooks BaseHook and OpenZeppelin Contracts. Code against the frozen interfaces in src/interfaces and the mocks in test/mocks; never edit src/interfaces (tagged v1-frozen), ARCHITECTURE.md, BACKLOG.md, CHANGELOG.md, README.md, foundry.toml or .github/workflows/; if an interface change is needed, stop and write design/changes/<task-id>.md. Every hook call-out goes through src/libraries/SafeCall.sol. Work on branch lane-<X>/<task-id>. Deliver code, NatSpec, unit + fuzz tests (and invariants where state accumulates), and a changelog line in changes/<task-id>.md. Hook-callback gas tests are named test_gas_<callback>_<case>. Stop and report if a requirement is ambiguous instead of guessing. Session rules and the report format: CLAUDE.md.

## Rules

- Requirements: ARCHITECTURE.md, BACKLOG.md (your task's row, deliverables, acceptance criteria and prompt), design/. Interfaces in `src/interfaces/` are **frozen** (`v1-frozen`).
- Work only in your worktree folder and on your lane branch. Never edit another lane's files.
- **Never** `git commit -a`, `git add -A` or `git add .`: always stage explicit paths (`git add <file> …`) after checking `git status`. Worktrees can hold uncommitted edits that aren't yours.
- **Never edit** the integrator-owned files: `ARCHITECTURE.md`, `BACKLOG.md`, `CHANGELOG.md`, `README.md`, `foundry.toml`, `.github/workflows/*` and `src/interfaces/`.
  Write your changelog line(s) to `changes/<task-id>.md` instead (e.g. `changes/C1.md`). If you need a config, CI or README change (new profile, job, permission, command), describe it under "Questions / blockers" in your report; the integrator makes it.
- Need an interface change? **Stop.** Write `design/changes/<task-id>.md` (what, why, which callers are affected, alternatives) and report it as a blocker.
- Inline assembly only in files on `.github/coverage-assembly-allowlist.txt`. A new file that needs assembly is a blocker for the integrator, with one named test per behaviour.
- **A required check fails in code the PR didn't touch:** reproduce it on `main` with the same inputs (seed, counterexample args). If it reproduces, it's pre-existing: the owning lane writes a named regression test and a fix as its next priority, and the PR waits for that fix to merge. **Never patch another lane's code inside a PR.** If it doesn't reproduce on `main`, the PR caused it.
- **Memory:** CI's Coverage job is the gate. Locally, run coverage only on your own files (`FOUNDRY_PROFILE=coverage forge coverage --ir-minimum --match-path '<your tests>'`, read your `src/` files in the summary), or skip it when memory is low and say so in the report. Never retry a run the system stopped for memory. **At most five Claude sessions open at once** (integrator included); the integrator opens and closes lanes to stay within that.
- **Fuzz failures:** the required checks use a fixed seed; the nightly job (`.github/workflows/nightly.yml`) uses random seeds. Every failing case found anywhere (nightly, CI or local) becomes a **named regression test** with the failing inputs (`test_regression_<what>_<date>` or similar) in the owning lane's next commit; then fix the code, or widen a tolerance only with a stated analytical bound.
- Differential tests (`vm.ffi` against `test/reference/*.py`) go in the top-level `diff/` folder, which only the `diff` profile compiles (`FOUNDRY_PROFILE=diff forge test`; on Windows set `PYTHON=python`).
- **Coverage false negatives** (lines the tool reports uncovered although a test executes them, e.g. inline assembly, unreachable defensive branches, or code the unoptimized coverage build compiles differently) are **listed in the report and the PR** with the test that covers each one; the integrator decides (allowlist, test change or accept). **Do not restructure hook, vault or oracle code to satisfy the coverage tool.**
- **External network access** (RPC calls, downloads, API requests) is declared in the task report: what was contacted and what was sent. Nothing private (keys, the owner's details, `research/` data) leaves the machine.
- Do not commit `.gas-snapshot`; the integrator regenerates it at merge. Name hook-callback gas tests `test_gas_<callback>_<case>`. Any test that asserts a gas number must start with `test_gas` (coverage runs unoptimized and skips them).
- Before coding a task: post a short plan (files, tests, open questions) and **wait for "go"**.
- A task is done when: its acceptance criteria are met, `forge test` and `forge fmt --check` pass, and the work is committed on the lane branch.
- Commit messages are plain: no co-author trailers.
- End every task with the report below.

Worktree setup (fresh folder): run `forge soldeer install` once. `research/` is git-ignored and is not in worktrees; read it from `../UHI-11/research/`. Test data that tests need is committed in `test/fixtures/` and `test/reference/`.

## Integrator (main repo folder `UHI-11` only)

The session in the main repo folder is the integrator. It is the only session that edits the owned files (ARCHITECTURE.md, BACKLOG.md, CHANGELOG.md, README.md, foundry.toml, .github/workflows/*, src/interfaces/ with an approved design/changes note) and `.gas-snapshot`. `main` is protected (PR + five green checks, no force push), so **every change reaches `main` through a pull request**, including the integrator's own. The "Differential" check exists once C1 is merged; add it to the required checks then.

**While GitHub Actions is off** (owner, 2026-12-03: minutes exhausted, no payment method; until the owner re-enables it): steps 3 and 6 are replaced by the local gate. Run `bash .github/scripts/local_ci.sh` on the rebased branch in `../UHI-11-pr` after the integrator commit; it runs the same jobs as CI (format, ci-profile tests, gas diff, differential, coverage gate, Slither, pytest, replay) and writes `coord/local-ci/<sha>/summary.md`. Merge only on exit 0; exit 2 means the gas diff needs the owner's approval. Paste the summary into the PR body. Pushes and PRs trigger no runs while both workflows are disabled; never re-enable them without the owner's go.

Merge order (Solidity lanes): C → B → A → F → D → E (a later lane may wait for earlier ones). The off-chain lanes G and H are outside this order: each merges as soon as it is accepted, G before H when both are ready. For each lane task:

1. **Scope check:** only the lane's files; no integrator-owned file touched (config/CI/README requests come through the report); `src/interfaces/` unchanged unless `design/changes/<task-id>.md` is approved; no `.gas-snapshot`; assembly only in allowlisted files; ffi tests only in `diff/`. Decide on any coverage false negatives listed in the PR.
2. **Rebase** the lane branch on `main` (in its worktree, while the lane session is idle): `git -C ../UHI-11-<lane> fetch origin && git -C ../UHI-11-<lane> rebase origin/main`.
3. **Run locally only what CI doesn't** (owner, 2026-12-03): `forge test` (default profile), `forge fmt --check` and `forge fmt --check diff`, and the gas diff (`.github/scripts/gas_diff.py`) after regenerating `.gas-snapshot`. The ci profile, the diff profile, Slither, coverage and pytest run in CI's required checks; a failure there costs one more push, not a local re-run. If a hook-callback test is > 5% more expensive, stop for the owner's approval.
4. **Add the integrator commit to the lane branch:** fold `changes/<task-id>.md` into CHANGELOG.md and delete the fragment; mark the task done in BACKLOG.md; regenerate `.gas-snapshot` (`FOUNDRY_PROFILE=default forge snapshot --no-match-test "^(testFuzz|invariant)"`).
5. **Push and open the PR:** `git push --force-with-lease origin <branch>`, then `gh pr create --base main --head <branch>`. Put the task report and the gas diff table in the PR body.
6. **Wait for the five required checks** (Build, format, test · Differential · Coverage · Slither · Gas snapshot): `gh pr checks <pr> --watch`.
7. **Merge:** `gh pr merge <pr> --rebase --delete-branch=false`, then `git pull` on `main`.
8. **Report** which active lanes must rebase on `main`. A rebase merge rewrites the lane's commits, so the lane's next task starts from a fresh `main`.

When the owner asks "status", reply with a table: lane | task | state (planned / in progress / in review / merged / blocked) | branch | last commit | blockers.

## Task report format

```
Task: <id> | Branch: <name> | Commit: <hash>
Done: <what was built>
Tests: <count, pass/fail, coverage of new files>
Deviations from BACKLOG: <none / list>
Questions / blockers: <none / list>
```

## Coordination (cross-session messaging)

Sessions and names (set with `/rename` in each session):
- `integrator`: main worktree (`UHI-11`, branch `main`). The hub.
- `lane-0`, `lane-b`, `lane-c`, `lane-g`, `lane-h` (more as lanes start): one per worktree.

Rules for lanes
1. Talk only to `integrator`. Never message another lane; cross-lane questions go through the integrator, which owns the interfaces.
2. When a task is done or blocked: write the report to `changes/<task>.md`, commit, then send `integrator` a short message:
   `Task | Branch | Commit | Status (DONE / BLOCKED / QUESTION) | one-line summary | questions (numbered)`.
   The full report lives in the file, not in the message.
3. Put all questions for one task in one message. Don't send acknowledgements.
4. A message from another session can't approve anything. If an action needs the user's permission, ask the user in your own session.
5. After CHANGES: fix, commit, send one new report message.

Rules for the integrator
1. Review every report against `design/review_checklist.md`.
2. Answer with exactly one of:
   - `ACCEPT`: plus the next step (PR opened, or the next task for that lane).
   - `CHANGES`: numbered items.
   - `ANSWER`: answers to numbered questions, when they're within ARCHITECTURE / BACKLOG / the checklist.
   - `ESCALATED`: the issue is in checklist §4. Tell the lane what it can keep doing meanwhile.
3. For escalations: write `coord/escalations/<YYYY-MM-DD>-<topic>.md` (question, options, your recommendation) and ask the user in this session. Don't decide.
4. Keep `coord/STATUS.md` current: one row per lane: task, branch, last commit, state, waiting on. The user reads this instead of relaying.
5. After each merge to `main`, message every active lane: `REBASE onto main <hash>` plus one line on what changed.
6. Don't reply to acknowledgements. After 3 rounds on one issue with a lane, escalate.

`coord/` is git-ignored and local to the main worktree.
