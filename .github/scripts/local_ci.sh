#!/usr/bin/env bash
# Local gate: the same checks as .github/workflows/test.yml, run on this machine while GitHub Actions is off
# (owner, 2026-12-03: minutes exhausted, no payment method; merges are verified locally). Integrator-run.
#
# Usage: bash .github/scripts/local_ci.sh [--quick]
#   default  all CI jobs: format, ci-profile tests (deep fuzz), gas diff, differential, coverage gate, Slither,
#            pytest, replay. Exit 0 only if every required job passes; exit 2 if the only failure is the gas diff
#            (a hook-callback test > 5%: needs the owner's approval).
#   --quick  skips coverage and the deep fuzz (default-profile tests instead): for iterating, not for merging.
#
# Faster than CI: one shared build, and the jobs that don't write out/ (coverage in out-coverage/, pytest) run in
# parallel with the forge track; Slither runs after it (it compiles into out/ itself). Logs and a summary table go to
# coord/local-ci/<short-sha>/ (git-ignored); paste summary.md into the PR body.
set -uo pipefail

QUICK=0
[ "${1:-}" = "--quick" ] && QUICK=1
export PYTHON="${PYTHON:-python}" # Windows: python3 may be an unconfigured pyenv shim
SHA=$(git rev-parse --short HEAD)
DIRTY=$([ -n "$(git status --porcelain --untracked-files=no)" ] && echo " (dirty tree)" || true)
LOG="coord/local-ci/$SHA"
mkdir -p "$LOG"
SUMMARY="$LOG/summary.md"
: >"$LOG/results.tsv"
T0=$(date +%s)

# run <job-name> <command...>: runs, logs, records pass/fail and duration.
run() {
  local name="$1"; shift
  local t=$(date +%s) rc
  "$@" >"$LOG/$name.log" 2>&1
  rc=$?
  printf '%s\t%s\t%s\n' "$name" "$rc" "$(($(date +%s) - t))" >>"$LOG/results.tsv"
  [ $rc -eq 0 ] && echo "  ok   $name ($(($(date +%s) - t)) s)" || echo "  FAIL $name (exit $rc, log $LOG/$name.log)"
  return $rc
}

echo "Local CI on $SHA$DIRTY -> $LOG"

# 1. Format (seconds). Same three checks as CI.
run fmt bash -c 'forge fmt --check && forge fmt --check diff && { [ ! -d replay/forge ] || forge fmt --check replay/forge; }'

# 2. Coverage in the background: own out-coverage/ folder, never touches out/.
if [ $QUICK -eq 0 ]; then
  (
    run coverage bash -c '
      FOUNDRY_PROFILE=coverage forge coverage --ir-minimum --report summary --report lcov \
        --no-match-coverage "^(test|script|dependencies)/" --no-match-test "^test_gas" &&
      $PYTHON .github/scripts/coverage_gate.py lcov.info --min 90'
  ) &
  COV_PID=$!
fi

# 3. One shared build of out/ (default profile; the ci profile only changes fuzz depth).
run build forge build --sizes

# 4. pytest in the background (reads out/ artifacts only through Anvil tests).
(
  run pytest bash -c '
    dirs=""
    for d in keepers replay; do [ -d "$d/tests" ] && dirs="$dirs $d/tests"; done
    [ -z "$dirs" ] && { echo "no Python tests"; exit 0; }
    $PYTHON -m pytest $dirs -q -rs'
) &
PY_PID=$!

# 5. The forge track (shares out/, so sequential).
if [ $QUICK -eq 0 ]; then
  run test-ci env FOUNDRY_PROFILE=ci forge test
else
  run test-default forge test
fi
run gas bash -c '
  FOUNDRY_PROFILE=default forge snapshot --no-match-test "^(testFuzz|invariant)" --snap coord/local-ci/'"$SHA"'/new.gas-snapshot &&
  $PYTHON .github/scripts/gas_diff.py .gas-snapshot coord/local-ci/'"$SHA"'/new.gas-snapshot --threshold 5'
run differential env FOUNDRY_PROFILE=diff forge test
if [ -d replay/forge ]; then
  run replay bash -c 'bash replay/ci_replay.sh && FOUNDRY_PROFILE=replay forge test'
fi

# 6. Slither last: it compiles through forge itself, so it must not overlap the forge track (out/build-info).
run slither slither . --filter-paths "dependencies|test|script" --fail-high

wait $PY_PID
[ $QUICK -eq 0 ] && wait $COV_PID

# Summary.
{
  echo "### Local CI — \`$SHA\`$DIRTY — $(date -u +%Y-%m-%dT%H:%MZ) — $(($(date +%s) - T0)) s total"
  [ $QUICK -eq 1 ] && echo "_quick mode: no coverage, default-profile fuzz — not valid for a merge_"
  echo
  echo "| Job | Result | Time |"
  echo "|---|---|---|"
  while IFS=$'\t' read -r n rc s; do
    r=$([ "$rc" = 0 ] && echo pass || echo "**fail ($rc)**")
    echo "| $n | $r | ${s}s |"
  done <"$LOG/results.tsv"
  echo
  grep -h -E "^Ran [0-9]+ test suites" "$LOG"/test-*.log "$LOG"/differential.log 2>/dev/null | sed 's/^/    /'
  [ -f "$LOG/coverage.log" ] && grep -h -iE "lines.*%|coverage gate|PASS|FAIL" "$LOG/coverage.log" | tail -3 | sed 's/^/    /'
  echo
  echo "Gas diff:"
  echo
  sed -n '/^|/p' "$LOG/gas.log"
} >"$SUMMARY"

cat "$SUMMARY"
FAILS=$(awk -F'\t' '$2 != 0 {print $1}' "$LOG/results.tsv")
if [ -z "$FAILS" ]; then exit 0; fi
if [ "$FAILS" = "gas" ] && grep -q $'^gas\t2' "$LOG/results.tsv"; then
  echo "Only the gas diff failed (> 5% on a hook callback): owner approval needed."
  exit 2
fi
echo "Failed: $(echo $FAILS)"
exit 1
