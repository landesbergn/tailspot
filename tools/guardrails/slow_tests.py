#!/usr/bin/env python3
"""Fail when one iOS test takes far too long.

    python3 tools/guardrails/slow_tests.py xcodebuild.log

One snapshot test once spent 178 s of every CI run waiting for 38 screens one
after another (PR #486), and nobody noticed for weeks because it passed. This
reads the durations Swift Testing prints and fails on a test over the budget.

The budget is about three times the slowest test today (28 s in CI,
2026-12-27), so a slow runner does not trip it. Suite totals are not judged.
"""

import re
import sys
from pathlib import Path

BUDGET_SECONDS = 90.0
_RESULT = re.compile(
    r"\bTest (?!run with )(?!case )(.+?)(?: with \d+ test cases?)? (?:passed|failed) after ([\d.]+) seconds")


def over_budget(log: str, budget: float = BUDGET_SECONDS) -> tuple[list[tuple[str, float]], int]:
    """(tests over the budget, number of test results read)."""
    results = [(m.group(1), float(m.group(2))) for m in _RESULT.finditer(log)]
    return [r for r in results if r[1] > budget], len(results)


def main() -> int:
    slow, seen = over_budget(Path(sys.argv[1]).read_text(encoding="utf-8", errors="replace"))
    if seen == 0:
        # A changed log format must not turn this into a check of nothing.
        print("::error title=No test durations found::tools/guardrails/slow_tests.py read no test results in the log.")
        return 1
    for name, seconds in slow:
        print(f"::error title=Slow test::{name} took {seconds:.0f} s, over the {BUDGET_SECONDS:.0f} s budget. "
              "Mount the screens together and wait once, or poll for the state instead of sleeping (PR #486).")
    if not slow:
        print(f"{seen} test results, none over {BUDGET_SECONDS:.0f} s.")
    return 1 if slow else 0


if __name__ == "__main__":
    sys.exit(main())
