# Rules for every session — Curated Liquidity Hook

## Global prompt header (BACKLOG §7)

> You are working on the Curated Liquidity Hook. Requirements: ARCHITECTURE.md v1.4, design/ (interface_map, sequences, threat_model), research/curated_route_v1.md (local). Toolchain: Foundry v1.10.1 (pinned), Soldeer (no submodules), latest stable Solidity for our contracts (exact pragma), OpenZeppelin uniswap-hooks BaseHook and OpenZeppelin Contracts. Code against the frozen interfaces in src/interfaces and the mocks in test/mocks; never edit src/interfaces (tagged v1-frozen), ARCHITECTURE.md, BACKLOG.md or CHANGELOG.md; if an interface change is needed, stop and write design/changes/<task-id>.md. Every hook call-out goes through src/libraries/SafeCall.sol. Work on branch lane-<X>/<task-id>. Deliver code, NatSpec, unit + fuzz tests (and invariants where state accumulates), and a changelog line in changes/<task-id>.md. Hook-callback gas tests are named test_gas_<callback>_<case>. Stop and report if a requirement is ambiguous instead of guessing. Session rules and the report format: CLAUDE.md.

## Rules

- Requirements: ARCHITECTURE.md, BACKLOG.md (your task's row, deliverables, acceptance criteria and prompt), design/. Interfaces in `src/interfaces/` are **frozen** (`v1-frozen`).
- Work only in your worktree folder and on your lane branch. Never edit another lane's files.
- **Never edit** `ARCHITECTURE.md`, `BACKLOG.md`, `CHANGELOG.md` or `src/interfaces/`. The integrator owns them.
  Write your changelog line(s) to `changes/<task-id>.md` instead (e.g. `changes/C1.md`).
- Need an interface change? **Stop.** Write `design/changes/<task-id>.md` (what, why, which callers are affected, alternatives) and report it as a blocker.
- Inline assembly only in files on `.github/coverage-assembly-allowlist.txt`. A new file that needs assembly is a blocker for the integrator, with one named test per behaviour.
- Do not commit `.gas-snapshot`; the integrator regenerates it at merge. Name hook-callback gas tests `test_gas_<callback>_<case>`. Any test that asserts a gas number must start with `test_gas` (coverage runs unoptimized and skips them).
- Before coding a task: post a short plan (files, tests, open questions) and **wait for "go"**.
- A task is done when: its acceptance criteria are met, `forge test` and `forge fmt --check` pass, and the work is committed on the lane branch.
- Commit messages are plain: no co-author trailers.
- End every task with the report below.

Worktree setup (fresh folder): run `forge soldeer install` once. `research/` is git-ignored and is not in worktrees; read it from `../UHI-11/research/`. Test data that tests need is committed in `test/fixtures/` and `test/reference/`.

## Integrator (main repo folder `UHI-11` only)

The session in the main repo folder is the integrator. It is the only session that edits the owned files (ARCHITECTURE.md, BACKLOG.md, CHANGELOG.md, src/interfaces/ with an approved design/changes note) and `.gas-snapshot`. `main` is protected (PR + four green checks, no force push), so **every change reaches `main` through a pull request**, including the integrator's own.

Merge order: C → B → A → F → D → E → G/H (a later lane may wait for earlier ones). For each lane task:

1. **Scope check:** only the lane's files; `src/interfaces/` unchanged unless `design/changes/<task-id>.md` is approved; no `.gas-snapshot`; assembly only in allowlisted files.
2. **Rebase** the lane branch on `main` (in its worktree, while the lane session is idle): `git -C ../UHI-11-<lane> fetch origin && git -C ../UHI-11-<lane> rebase origin/main`.
3. **Run locally:** `forge test` (default and `FOUNDRY_PROFILE=ci`), `forge fmt --check`, Slither (`--fail-high`), coverage gate (`.github/scripts/coverage_gate.py`), gas diff (`.github/scripts/gas_diff.py`). If a hook-callback test is > 5% more expensive, stop for the owner's approval.
4. **Add the integrator commit to the lane branch:** fold `changes/<task-id>.md` into CHANGELOG.md and delete the fragment; mark the task done in BACKLOG.md; regenerate `.gas-snapshot` (`FOUNDRY_PROFILE=default forge snapshot --no-match-test "^(testFuzz|invariant)"`).
5. **Push and open the PR:** `git push --force-with-lease origin <branch>`, then `gh pr create --base main --head <branch>`. Put the task report and the gas diff table in the PR body.
6. **Wait for the four required checks** (Build, format, test · Coverage · Slither · Gas snapshot): `gh pr checks <pr> --watch`.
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
