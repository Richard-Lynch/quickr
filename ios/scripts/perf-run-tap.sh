#!/usr/bin/env bash
# PERF (M2-1, docs/specs/run-epic.md §3.1): how long a run tap takes to reach the write, the
# screen, the Live Activity's update and the widgets' reload, twenty taps on each in-app path
# (PerfRunTapUITests), then twenty Live Activity taps through the app's own code
# (RunLatencyIntentTests). Real time, so apart from the plans, which skip them. Read the
# "PERF ..." lines of the output. Usage: perf-run-tap.sh <simulator name or UDID> [extra xcodebuild args...]
source "$(dirname "$0")/common.sh"
sim="$1"; shift
# xcodebuild hands TEST_RUNNER_<name> to the test runner as <name>.
export TEST_RUNNER_QUICKR_UIT_PERF=1
"$(dirname "$0")/test.sh" UI "$sim" -only-testing:QuickRUITests/PerfRunTapUITests "$@"
"$(dirname "$0")/test.sh" Unit "$sim" -only-testing:QuickRTests/RunLatencyIntentTests "$@"
