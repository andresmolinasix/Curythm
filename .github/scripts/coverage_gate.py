#!/usr/bin/env python3
"""Line-coverage gate for src/ (CI "coverage" job).

forge coverage does not record hits for inline-assembly (Yul) statements, so those lines always read 0.
They are excluded ONLY for files listed in .github/coverage-assembly-allowlist.txt, and only if every named
behaviour test of the entry exists. Any other src/ file containing assembly fails the gate.

Usage: python3 .github/scripts/coverage_gate.py lcov.info [--min 90]
"""
import re
import sys
from pathlib import Path

ALLOWLIST = Path(".github/coverage-assembly-allowlist.txt")
ASM = re.compile(r"(^|[^A-Za-z0-9_])assembly([^A-Za-z0-9_]|$)")


def strip_comments(src: str) -> list[str]:
    """Blank out // and /* */ comments, keeping line numbers."""
    src = re.sub(r"/\*.*?\*/", lambda m: "\n" * m.group(0).count("\n"), src, flags=re.S)
    return [re.sub(r"//.*", "", line) for line in src.split("\n")]


def assembly_lines(path: str) -> set[int]:
    lines, out, depth, inside = strip_comments(Path(path).read_text(encoding="utf-8")), set(), 0, False
    for n, line in enumerate(lines, 1):
        if not inside and ASM.search(line):
            inside, depth = True, 0
        if inside:
            out.add(n)
            for c in line:
                if c == "{":
                    depth += 1
                elif c == "}":
                    depth -= 1
                    if depth == 0:
                        inside = False
                        break
    return out


def load_allowlist(errors: list[str]) -> dict[str, list[str]]:
    entries = {}
    for raw in ALLOWLIST.read_text(encoding="utf-8").splitlines():
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = [p.strip() for p in line.split("|")]
        if len(parts) != 3:
            errors.append(f"allowlist: malformed line: {raw}")
            continue
        src, test, names = parts
        names = [x.strip() for x in names.split(",") if x.strip()]
        test_path = Path(test)
        if not test_path.is_file():
            errors.append(f"allowlist: {src}: test file {test} not found")
            continue
        body = test_path.read_text(encoding="utf-8")
        missing = [x for x in names if not re.search(rf"function\s+{re.escape(x)}\s*\(", body)]
        if not names:
            errors.append(f"allowlist: {src}: no behaviour tests named")
        if missing:
            errors.append(f"allowlist: {src}: missing behaviour tests in {test}: {', '.join(missing)}")
        entries[src] = names
    return entries


def main() -> int:
    args = sys.argv[1:]
    minimum = 90.0
    if "--min" in args:
        i = args.index("--min")
        minimum = float(args[i + 1])
        del args[i : i + 2]
    lcov = Path(args[0] if args else "lcov.info")

    errors: list[str] = []
    allow = load_allowlist(errors)
    lf = lh = skipped = 0
    seen_asm: set[str] = set()
    current, asm, insrc = None, set(), False

    for line in lcov.read_text(encoding="utf-8").splitlines():
        if line.startswith("SF:"):
            current = line[3:].replace("\\", "/")
            insrc = current.startswith("src/")
            asm = assembly_lines(current) if insrc else set()
            if asm:
                seen_asm.add(current)
                if current not in allow:
                    errors.append(
                        f"{current}: contains inline assembly but has no entry in {ALLOWLIST} "
                        "(add one with named behaviour tests; needs integrator approval)"
                    )
        elif insrc and line.startswith("DA:"):
            n, hits = line[3:].split(",")[:2]
            if int(n) in asm and current in allow:
                skipped += 1
                continue
            lf += 1
            lh += int(hits) > 0

    for src in allow:
        if src not in seen_asm:
            print(f"note: allowlisted {src} has no assembly in this coverage run (stale entry?)")

    if lf == 0:
        print("No instrumented lines in src/ yet; gate skipped.")
    else:
        pct = 100.0 * lh / lf
        print(f"src/ line coverage: {pct:.2f}% ({lh}/{lf}; {skipped} allowlisted inline-assembly lines excluded)")
        if pct < minimum:
            errors.append(f"coverage {pct:.2f}% is below {minimum:g}%")

    for e in errors:
        print(f"::error::{e}")
    return 1 if errors else 0


if __name__ == "__main__":
    sys.exit(main())
