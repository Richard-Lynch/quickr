#!/usr/bin/env python3
"""Lists the tests and suites that started and never reported a result, from xcodebuild's output.

Usage: unfinished-tests.py <file with xcodebuild's output>

hang-evidence.sh runs it when the watchdog is about to kill a hung test run. It reads both
formats: Swift Testing ("◇ Test name() started.", then "✔ Test name() passed after 0.1 seconds.",
or failed, or skipped) and XCTest ("Test Case '-[A b]' started.", then "… passed (0.1 seconds).").
"""

import collections
import re
import sys

SWIFT_TESTING = re.compile(r"(Test|Suite) (.+?) (started|passed|failed|skipped)\b")
XCTEST = re.compile(r"Test Case '(.+?)' (started|passed|failed)\b")


def unfinished(lines):
    """Returns (names still open, in the order they started; how many started)."""
    open_count = collections.Counter()
    order = []
    for line in lines:
        match = XCTEST.search(line)
        if match:
            key, what = "Test Case " + match.group(1), match.group(2)
        else:
            match = SWIFT_TESTING.search(line)
            # "Test run started." and XCTest's "Test Suite 'All tests' started" are not tests.
            if (
                not match
                or match.group(2) == "run"
                or line.lstrip().startswith("Test Suite")
            ):
                continue
            key, what = match.group(1) + " " + match.group(2), match.group(3)
        if what == "started":
            open_count[key] += 1
            order.append(key)
        else:
            open_count[key] -= 1
    left = list(dict.fromkeys(key for key in order if open_count[key] > 0))
    return left, len(order)


def main(argv):
    if len(argv) != 2:
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        return 2
    try:
        with open(argv[1], errors="replace") as handle:
            left, started = unfinished(handle)
    except OSError as error:
        print(f"unfinished-tests: cannot read {argv[1]}: {error}", file=sys.stderr)
        return 1
    print(f"{len(left)} started and not finished (of {started} started):")
    for key in left:
        print("  " + key)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
