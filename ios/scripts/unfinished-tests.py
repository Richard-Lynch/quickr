#!/usr/bin/env python3
"""Reads xcodebuild's output of a test run that did not finish.

Usage: unfinished-tests.py [--failed | --only-time-limits] <file with xcodebuild's output>

Without --failed: lists the tests and suites that started and never reported a result
(hang-evidence.sh, when the watchdog is about to kill a hung test run).
With --failed: lists the tests that reported a failure, one per line, and nothing when there
were none (test.sh, which must not retry a hung run into a pass when a test had already failed).
With --only-time-limits: lists the tests that ran out of their time limit, and only when that is
every failure the run reported; nothing when anything else failed too, or nothing did (test.sh,
which retries such a run once on a starved runner).

Both formats are read: Swift Testing ("◇ Test name() started.", then "✔ Test name() passed
after 0.1 seconds.", or failed, or skipped; "✘ Test name() recorded an issue at …") and XCTest
("Test Case '-[A b]' started.", then "… passed (0.1 seconds)." or failed).
"""

import collections
import re
import sys

# The result word is read at the line's end, greedily: a test's display name may itself say
# "failed" or "started" ("R8 · a failed registration is tried again").
SWIFT_TESTING = re.compile(
    r"(Test|Suite) (.+) (?:(started)\.\s*$|(passed|failed) after [\d.]+ seconds|(skipped)(?:[.:]|\s*$))"
)
XCTEST = re.compile(r"Test Case '(.+?)' (started|passed|failed)\b")


def what_of(match):
    return match.group(3) or match.group(4) or match.group(5)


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
                # A parameterised test's cases report no result of their own; the test does.
                or match.group(2).startswith("case passing ")
                or line.lstrip().startswith("Test Suite")
            ):
                continue
            key, what = match.group(1) + " " + match.group(2), what_of(match)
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
        if match and what_of(match) == "failed":
            names.append(match.group(1) + " " + match.group(2))
    return list(dict.fromkeys(names))


TIME_LIMIT = "Time limit was exceeded"
# A test process that died. Not "Restarting after unexpected exit, crash, or test timeout": the
# test host is also restarted after a time limit.
CRASH = re.compile(r"Test crashed|crashed with signal|Program crashed")


def only_time_limits(lines):
    """Returns the tests that ran out of time, or [] when any other failure was reported.

    A Swift Testing test that runs out of time records one issue naming the limit; its suite
    and the run then report a failure of their own, which says nothing more. Everything else
    counts as another failure: an issue of any other kind, a failed XCTest case, a test or
    suite reported failed with no issue recorded, a crash.
    """
    limited, other, failed_lines = [], [], []
    for line in lines:
        if CRASH.search(line):
            other.append(line.strip())
            continue
        match = XCTEST.search(line)
        if match:
            if match.group(2) == "failed":
                other.append("Test Case " + match.group(1))
            continue
        if line.lstrip().startswith("Test Suite"):
            continue
        match = SWIFT_TESTING_ISSUE.search(line)
        if match:
            name = match.group(1) + " " + match.group(2)
            (limited if TIME_LIMIT in line else other).append(name)
            continue
        match = SWIFT_TESTING.search(line)
        if match and what_of(match) == "failed":
            failed_lines.append((match.group(1), match.group(2)))
    for kind, name in failed_lines:
        # The run's and a suite's own line follow from the issues; a test's must have one.
        derived = name.startswith("run ") or kind == "Suite"
        if (derived and not limited) or (
            not derived and kind + " " + name not in limited
        ):
            other.append(kind + " " + name)
    return [] if other else list(dict.fromkeys(limited))


def main(argv):
    want_failed = argv[1:2] == ["--failed"]
    want_limits = argv[1:2] == ["--only-time-limits"]
    if want_failed or want_limits:
        argv = argv[:1] + argv[2:]
    if len(argv) != 2:
        print(__doc__.strip().splitlines()[2], file=sys.stderr)
        return 2
    try:
        with open(argv[1], errors="replace") as handle:
            if want_limits:
                print("\n".join(only_time_limits(handle)), end="")
                return 0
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
