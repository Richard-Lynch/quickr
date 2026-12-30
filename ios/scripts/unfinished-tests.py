#!/usr/bin/env python3
"""Reads xcodebuild's output of a test run that did not finish.

Usage: unfinished-tests.py [--failed] <file with xcodebuild's output>

Without --failed: lists the tests and suites that started and never reported a result
(hang-evidence.sh, when the watchdog is about to kill a hung test run).
With --failed: lists the tests that reported a failure, one per line, and nothing when there
were none (test.sh, which must not retry a hung run into a pass when a test had already failed).

Both formats are read: Swift Testing ("◇ Test name() started.", then "✔ Test name() passed
after 0.1 seconds.", or failed, or skipped; "✘ Test name() recorded an issue at …") and XCTest
("Test Case '-[A b]' started.", then "… passed (0.1 seconds)." or failed).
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


SWIFT_TESTING_ISSUE = re.compile(r"(Test|Suite) (.+?) recorded an issue\b")


def failed(lines):
    """Returns the tests and suites that reported a failure, in the order they did."""
    names = []
    for line in lines:
        match = XCTEST.search(line)
        if match:
            if match.group(2) == "failed":
                names.append("Test Case " + match.group(1))
            continue
        if line.lstrip().startswith("Test Suite"):
            continue
        match = SWIFT_TESTING_ISSUE.search(line)
        if match:
            names.append(match.group(1) + " " + match.group(2))
            continue
        match = SWIFT_TESTING.search(line)
        if match and match.group(3) == "failed":
            names.append(match.group(1) + " " + match.group(2))
    return list(dict.fromkeys(names))


def main(argv):
    want_failed = argv[1:2] == ["--failed"]
    if want_failed:
        argv = argv[:1] + argv[2:]
    if len(argv) != 2:
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        return 2
    try:
        with open(argv[1], errors="replace") as handle:
            if want_failed:
                print("\n".join(failed(handle)), end="")
                return 0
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
