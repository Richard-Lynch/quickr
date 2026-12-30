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
# A test process that died, in any of xcodebuild's wordings. Lines that report a test's own
# event are not read for it: a test may be named "…ThenCrashRemovesTheCreate…".
CRASH = re.compile(
    r"crash|unexpected(?:ly)? exit|exited (?:with|before)|fatal error|terminated"
    r"|signal (?:kill|abrt|segv|trap|ill|bus)|lost connection to the test",
    re.I,
)
# Printed when xcodebuild starts the test host again. It is all three at once, so on its own
# it proves no crash: the host is also restarted after a time limit.
RESTART = "Restarting after unexpected exit, crash, or test timeout"
# Swift Testing's own issue for a time limit, whole: the location, then exactly this text to
# the end of the line. An expectation's issue says "Expectation failed" there first, and a
# display name comes before "recorded an issue", so neither can match by quoting the phrase.
TIME_LIMIT_ISSUE = re.compile(
    r"(Test) (.+) recorded an issue at [^\s:]+:\d+:\d+: Time limit was exceeded: \d+(?:\.\d+)? seconds\s*$"
)


def crash(line):
    """The line, when it reports a dead test process and is no test's own event line."""
    if (
        SWIFT_TESTING.search(line)
        or XCTEST.search(line)
        or SWIFT_TESTING_ISSUE.search(line)
    ):
        return None
    return line.strip() if CRASH.search(line) else None


def failed(lines):
    """Returns what reported a failure, in order: tests, suites, and a dead test process.

    A restarted test host counts: whatever ended it, the run is not one a retry may turn green.
    """
    names = []
    for line in lines:
        if crash(line):
            names.append("test process: " + crash(line)[:200])
            continue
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


def only_time_limits(lines):
    """Returns the tests that ran out of time, or [] when any other failure was reported.

    Only what is positively a time limit counts as one: Swift Testing's issue for it, whole
    (TIME_LIMIT_ISSUE). Its suite and the run then report a failure of their own, and the test
    host is restarted (RESTART), which say nothing more. Everything else is another failure:
    an issue of any other wording, a failed XCTest case, a test reported failed with no
    time-limit issue, a suite or run reported failed with none at all, a dead test process.
    """
    limited, other, failed_lines = [], [], []
    for line in lines:
        if crash(line):
            if RESTART not in line:
                other.append(crash(line))
            continue
        match = XCTEST.search(line)
        if match:
            if match.group(2) == "failed":
                other.append("Test Case " + match.group(1))
            continue
        if line.lstrip().startswith("Test Suite"):
            continue
        match = TIME_LIMIT_ISSUE.search(line)
        if match:
            limited.append("Test " + match.group(2))
            continue
        match = SWIFT_TESTING_ISSUE.search(line)
        if match:
            other.append(match.group(1) + " " + match.group(2))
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
