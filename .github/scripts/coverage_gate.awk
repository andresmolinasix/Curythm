# Line-coverage gate for src/ (CI "coverage" job).
# Counts lcov DA entries itself and skips lines inside inline `assembly { ... }` blocks: forge coverage
# does not record hits for Yul statements, so those lines always read 0 even when tests execute them
# (SafeCall's are exercised by test/unit/SafeCall.t.sol). Every other line counts toward the threshold.
# Usage: awk -v min=90 -f .github/scripts/coverage_gate.awk lcov.info
function mark_asm(file,    line, n, depth, inasm, i, c) {
    delete asm
    n = 0; depth = 0; inasm = 0
    while ((getline line < file) > 0) {
        n++
        sub(/\/\/.*/, "", line)   # ignore // and /// comments (NatSpec may mention "assembly")
        if (!inasm && line ~ /(^|[^A-Za-z0-9_])assembly([^A-Za-z0-9_]|$)/) { inasm = 1; depth = 0 }
        if (inasm) {
            asm[n] = 1
            for (i = 1; i <= length(line); i++) {
                c = substr(line, i, 1)
                if (c == "{") depth++
                else if (c == "}") { depth--; if (depth == 0) { inasm = 0; break } }
            }
        }
    }
    close(file)
}
/^SF:/ { file = substr($0, 4); insrc = (file ~ /^src\//); if (insrc) mark_asm(file); next }
insrc && /^DA:/ {
    split(substr($0, 4), a, ",")
    if (a[1] in asm) { skipped++; next }
    lf++; if (a[2] + 0 > 0) lh++
}
END {
    if (lf == 0) { print "No instrumented lines in src/ yet; gate skipped."; exit 0 }
    pct = 100 * lh / lf
    printf "src/ line coverage: %.2f%% (%d/%d; %d inline-assembly lines not instrumented, excluded)\n", pct, lh, lf, skipped
    if (pct < min) { printf "Coverage below %d%%\n", min; exit 1 }
}
