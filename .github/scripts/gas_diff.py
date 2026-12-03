#!/usr/bin/env python3
"""Compare two `forge snapshot` files and flag hook-callback gas increases.

Usage: python3 .github/scripts/gas_diff.py <base .gas-snapshot> <new snapshot> [--threshold 5]

Prints every changed, added and removed test. Exit code 2 if a hook-callback test (name contains beforeInitialize,
afterInitialize, beforeAddLiquidity, beforeRemoveLiquidity, beforeSwap or afterSwap; convention:
test_gas_<callback>_<case>) got more than --threshold percent more expensive. Those increases need the
project owner's approval before merge. Exit 0 otherwise.
"""
import re
import sys
from pathlib import Path

LINE = re.compile(r"^(?P<name>\S+\([^)]*\)) \((?:gas: (?P<gas>\d+)|.*?μ: (?P<mu>\d+).*?)\)$")
HOOK = re.compile(r"(beforeInitialize|afterInitialize|beforeAddLiquidity|beforeRemoveLiquidity|beforeSwap|afterSwap|callOuts)", re.I)


def load(path: str) -> dict[str, int]:
    out = {}
    for line in Path(path).read_text(encoding="utf-8").splitlines():
        m = LINE.match(line.strip())
        if m:
            out[m["name"]] = int(m["gas"] or m["mu"])
    return out


def main() -> int:
    args = sys.argv[1:]
    threshold = 5.0
    if "--threshold" in args:
        i = args.index("--threshold")
        threshold = float(args[i + 1])
        del args[i : i + 2]
    base, new = load(args[0]), load(args[1])
    flagged = []
    rows = []
    for name in sorted(set(base) | set(new)):
        b, n = base.get(name), new.get(name)
        if b == n:
            continue
        if b is None:
            rows.append(f"| added   | {name} | — | {n} | |")
            continue
        if n is None:
            rows.append(f"| removed | {name} | {b} | — | |")
            continue
        pct = 100.0 * (n - b) / b if b else 0.0
        hook = bool(HOOK.search(name))
        mark = "**NEEDS APPROVAL**" if hook and pct > threshold else ("hook" if hook else "")
        if hook and pct > threshold:
            flagged.append(name)
        rows.append(f"| changed | {name} | {b} | {n} ({pct:+.2f}%) | {mark} |")
    if not rows:
        print("Gas snapshot: no changes.")
        return 0
    print("| | test | base | new | |\n|---|---|---|---|---|")
    print("\n".join(rows))
    if flagged:
        print(f"\n{len(flagged)} hook-callback test(s) above +{threshold:g}%: owner approval required.")
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main())
