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
- Do not commit `.gas-snapshot`; the integrator regenerates it at merge. Name hook-callback gas tests `test_gas_<callback>_<case>`.
- Before coding a task: post a short plan (files, tests, open questions) and **wait for "go"**.
- A task is done when: its acceptance criteria are met, `forge test` and `forge fmt --check` pass, and the work is committed on the lane branch.
- Commit messages are plain: no co-author trailers.
- End every task with the report below.

Worktree setup (fresh folder): run `forge soldeer install` once. `research/` is git-ignored and is not in worktrees; read it from `../UHI-11/research/`. Test data that tests need is committed in `test/fixtures/` and `test/reference/`.

Integrator exception: the session in the main repo folder (`UHI-11`, branch `main`) is the integrator. It edits the owned files, merges lanes and maintains `.gas-snapshot`.

## Task report format

```
Task: <id> | Branch: <name> | Commit: <hash>
Done: <what was built>
Tests: <count, pass/fail, coverage of new files>
Deviations from BACKLOG: <none / list>
Questions / blockers: <none / list>
```
