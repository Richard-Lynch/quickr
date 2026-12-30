#!/usr/bin/env bash
# Tests for what test.sh does when the watchdog kills a hung test run: evidence is collected
# before the kill, the tests are retried once on the same build when IOS_TEST_HANG_RETRIES allows
# it, and a second hang, or a hang before the tests, fails. Against a fake xcodebuild whose
# `test` starts its tests and hangs (FAKE_TEST) and a fake `xcrun simctl`; no Xcode needed.
# Also hang-evidence.sh itself: the tests it reports as started and not finished.
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/quickr-hangtest.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
fails=0
fail() { echo "FAIL $*"; fails=$((fails + 1)); }
check() {  # check <name> <expected status> <actual status> [output must contain]
  if [[ "$3" == "$2" && ( -z "${4:-}" || "$out" == *"$4"* ) ]]; then echo "ok   $1"
  else fail "$1: status $3 (want $2); output: $out"; fi
}
UDID=11111111-2222-3333-4444-555555555555
mkdir -p "$tmp/bin" "$tmp/build/spm/checkouts"
cat >"$tmp/bin/xcodebuild" <<SH
#!/usr/bin/env bash
[[ "\$1" == -version ]] && { echo "Xcode 27.1"; exit 0; }
action="\${!#}"
echo "\$action \$*" >>"$tmp/calls"
hang() { echo "◇ Test run started."; echo "◇ Test stuck() started."; echo "◇ Test fine() started."; echo "✔ Test fine() passed after 0.1 seconds."; sleep 120; }
RESTART="Restarting after unexpected exit, crash, or test timeout; summary will include totals from previous launches."
limits() {
  echo "◇ Test run started."; echo "◇ Test slow() started."; echo "◇ Test slower() started."
  echo "✘ Test slow() recorded an issue at A.swift:9:2: Time limit was exceeded: 300.000 seconds"
  echo "✘ Test slower() recorded an issue at B.swift:4:6: Time limit was exceeded: 300.000 seconds"
  echo "✘ Suite ATests failed after 300.1 seconds with 1 issue."
  echo "✘ Test run with 2 tests in 2 suites failed after 300.2 seconds with 2 issues."
}
case "\$action:\${FAKE_TEST:-hang}" in
  test:hang | test:always | test-without-building:always) hang ;;
  test:build-hang) echo "Compiling"; sleep 120 ;;
  test:fail) echo "◇ Test run started."; echo "** TEST FAILED **"; exit 65 ;;
  test:fail-then-hang) echo "◇ Test broken() started."; echo "✘ Test broken() recorded an issue at A.swift:3:5: Expectation failed"
    echo "✘ Test broken() failed after 0.2 seconds with 1 issue."; hang ;;
  test:late-fail) (sleep 4; echo "Test Case '-[LegacyTests testLate]' failed (0.3 seconds).") & hang ;;
  test:limits | test:limits-twice | test-without-building:limits-twice) limits; echo "** TEST FAILED **"; exit 65 ;;
  test:crash-then-hang) echo "◇ Test run started."; echo "◇ Test boom() started."
    echo "Restarting after unexpected exit, crash, or test timeout; summary will include totals from previous launches."; hang ;;
  test:program-crash-then-hang) echo "QuickR (4242) encountered an error (Crash: QuickR at boom())"; hang ;;
  test:limits-and-crash) limits; echo "Test crashed with signal trap."; echo "** TEST FAILED **"; exit 65 ;;
  test:quoted-limit) echo "◇ Test run started."; echo '◇ Test "Time limit was exceeded: 300.000 seconds" started.'
    echo '✘ Test "Time limit was exceeded: 300.000 seconds" recorded an issue at A.swift:3:5: Expectation failed: (message → "Time limit was exceeded: 300.000 seconds") == "x"'
    echo '✘ Test "Time limit was exceeded: 300.000 seconds" recorded an issue at A.swift:4:5: Expectation failed: Time limit was exceeded: 300.000 seconds'
    echo "** TEST FAILED **"; exit 65 ;;
  test:limits-and-fail) limits; echo "✘ Test broken() recorded an issue at A.swift:3:5: Expectation failed"
    echo "✘ Test broken() failed after 0.2 seconds with 1 issue."; echo "** TEST FAILED **"; exit 65 ;;
  # Trial c's shape (30 Dec 2026): time limits, then the test host is restarted, and a test that
  # was in flight never reports and is not run again.
  test:cut | test:cut-short) echo "◇ Test run started."; echo "◇ Test fine() started."; echo "◇ Test inflight() started."
    limits; echo "\$RESTART"; echo "◇ Test run started."; echo "✔ Test fine() passed after 0.1 seconds."
    echo "** TEST FAILED **"; exit 65 ;;
  test-without-building:cut) echo "◇ Test run started."
    for t in "fine()" "inflight()" "slow()" "slower()"; do echo "◇ Test \$t started."; echo "✔ Test \$t passed after 0.1 seconds."; done
    echo "** TEST SUCCEEDED **" ;;
  test:restart-first) echo "◇ Test run started."; echo "◇ Test boom() started."; echo "\$RESTART"; limits
    echo "** TEST FAILED **"; exit 65 ;;
  test:limits-and-unfinished) limits; echo "◇ Test vanished() started."; echo "** TEST FAILED **"; exit 65 ;;
  test:no-tests | test-without-building:hang-then-no-tests | test-without-building:limits-then-no-tests)
    echo "◇ Test run started."; echo "** TEST SUCCEEDED **" ;;
  test:hang-then-no-tests) hang ;;
  test:limits-then-no-tests) limits; echo "** TEST FAILED **"; exit 65 ;;
  *) echo "◇ Test run started."; echo "◇ Test fine() started."; echo "✔ Test fine() passed after 0.1 seconds."
    echo '✔ Test many(_:) with 2 test cases passed after 0.1 seconds.'; echo "** TEST SUCCEEDED **" ;;
esac
SH
printf '#!/bin/sh\nexit 0\n' >"$tmp/bin/xcodegen"
cat >"$tmp/bin/xcrun" <<SH
#!/usr/bin/env bash
echo "\$*" >>"$tmp/xcrun.calls"
case "\$*" in "simctl list devices"*) echo "-- iOS 27.0 --"; echo "    quickR ($UDID) (Booted)" ;; *) echo "fake xcrun \$*" ;; esac
exit 0
SH
cat >"$tmp/bin/evidence" <<SH
#!/usr/bin/env bash
mkdir -p "\$2"
echo "\$1 \$IOS_WATCHDOG_PHASE" >"\$2/collected"
grep -c started "\$IOS_WATCHDOG_LOG" >>"\$2/collected"
pgrep -f "$tmp/bin/xcodebuild" >/dev/null && echo "xcodebuild still there" >>"\$2/collected"
exit 0
SH
chmod +x "$tmp/bin/"*
# run [VAR=value ...]: test.sh for the Unit plan with the fakes, a 3 s test limit, under CI
# (so it neither clones nor boots a simulator). Sets out and status.
n=0
run() {
  n=$((n + 1)); dir="$tmp/results-$n"; : >"$tmp/calls"; : >"$tmp/xcrun.calls"; : >"$tmp/summary"
  out="$(env -u IOS_SIM_PREBOOT -u IOS_TEST_HANG_RETRIES -u IOS_TEST_TIME_LIMIT_RETRIES -u GITHUB_ACTIONS PATH="$tmp/bin:/usr/bin:/bin:/usr/sbin:/sbin" \
    CI=true IOS_BUILD_DIR="$tmp/build" IOS_RESULT_BUNDLE="$dir/Unit.xcresult" IOS_HANG_EVIDENCE="$tmp/bin/evidence" \
    IOS_WATCHDOG_SILENCE_SECS=30 IOS_WATCHDOG_TEST_SILENCE_SECS=3 IOS_WATCHDOG_HEARTBEAT_SECS=0 \
    GITHUB_STEP_SUMMARY="$tmp/summary" "$@" "$here/../test.sh" Unit "$UDID" CODE_SIGNING_ALLOWED=NO 2>&1)"; status=$?
}

run IOS_TEST_HANG_RETRIES=1
check "a hung test run is retried once and the retry's result counts" 0 "$status" "retry 1 of 1"
[[ "$(sed -n 1p "$tmp/calls")" == "test "*"-resultBundlePath $dir/Unit.xcresult"*"CODE_SIGNING_ALLOWED=NO test" ]] \
  || fail "the first call was not the plan's test: $(cat "$tmp/calls")"
[[ "$(sed -n 2p "$tmp/calls")" == "test-without-building "*"-testPlan Unit -resultBundlePath $dir/Unit-retry1.xcresult"*"CODE_SIGNING_ALLOWED=NO test-without-building" ]] \
  || fail "the retry was not tests only, into its own bundle: $(cat "$tmp/calls")"
(( $(wc -l <"$tmp/calls") == 2 )) || fail "not exactly two xcodebuild calls: $(cat "$tmp/calls")"
[[ "$(cat "$dir/hang-evidence-1/collected" 2>/dev/null)" == "$UDID test"$'\n'"3"$'\n'"xcodebuild still there" ]] \
  && echo "ok   evidence is collected before the kill, with the output so far" \
  || fail "the evidence hook did not run before the kill: $(cat "$dir/hang-evidence-1/collected" 2>&1)"
grep -q "simctl shutdown $UDID" "$tmp/xcrun.calls" && echo "ok   the simulator is shut down before the retry (CI)" \
  || fail "no simulator shutdown before the retry: $(cat "$tmp/xcrun.calls")"
grep -q "hung and were retried" "$tmp/summary" && grep -q "The retry passed" "$tmp/summary" \
  && echo "ok   the job summary says a retry happened and passed" || fail "summary: $(cat "$tmp/summary")"

run IOS_TEST_HANG_RETRIES=1 FAKE_TEST=always
check "a second hang fails the run" 124 "$status" "with the tests running"
(( $(wc -l <"$tmp/calls") == 2 )) || fail "a second hang was retried again: $(cat "$tmp/calls")"
[[ -f "$dir/hang-evidence-2/collected" ]] || fail "no evidence from the second hang"
grep -q "The retry passed" "$tmp/summary" && fail "the summary claims the retry passed: $(cat "$tmp/summary")"

run
check "without IOS_TEST_HANG_RETRIES a hang fails at once" 124 "$status"
(( $(wc -l <"$tmp/calls") == 1 )) || fail "retried without being asked: $(cat "$tmp/calls")"
[[ -f "$dir/hang-evidence-1/collected" ]] || fail "no evidence without a retry"
grep -q "simctl shutdown $UDID" "$tmp/xcrun.calls" || fail "the simulator was left running after the hang (CI)"

run IOS_TEST_HANG_RETRIES=1 FAKE_TEST=build-hang IOS_WATCHDOG_SILENCE_SECS=3
check "a hang before the tests is not retried" 124 "$status" "(IOS_WATCHDOG_SILENCE_MIN)"
(( $(wc -l <"$tmp/calls") == 1 )) || fail "a build hang was retried: $(cat "$tmp/calls")"
[[ "$(sed -n 1p "$dir/hang-evidence-1/collected" 2>/dev/null)" == "$UDID build" ]] || fail "no evidence from a build hang"

run IOS_TEST_HANG_RETRIES=1 FAKE_TEST=fail
check "a test failure is not retried" 65 "$status"
(( $(wc -l <"$tmp/calls") == 1 )) || fail "a failed run was retried: $(cat "$tmp/calls")"

# A test that failed before the hang: a passing retry must not hide it.
run IOS_TEST_HANG_RETRIES=1 FAKE_TEST=fail-then-hang
check "a failure, then a hang: not retried, the run fails naming the test" 65 "$status" "  Test broken()"
(( $(wc -l <"$tmp/calls") == 1 )) || fail "a run with a failed test was retried: $(cat "$tmp/calls")"
grep -q "failed, then hung" "$tmp/summary" && grep -q -- "- Test broken()" "$tmp/summary" || fail "summary: $(cat "$tmp/summary")"
grep -q "The retry passed" "$tmp/summary" && fail "the summary claims a retry passed: $(cat "$tmp/summary")"
# ...also a failure printed after the watchdog decided to kill, while the evidence is collected.
cat >"$tmp/bin/slow-evidence" <<SH
#!/usr/bin/env bash
sleep 3
SH
chmod +x "$tmp/bin/slow-evidence"
run IOS_TEST_HANG_RETRIES=1 FAKE_TEST=late-fail IOS_HANG_EVIDENCE="$tmp/bin/slow-evidence"
check "a failure that arrives during evidence collection counts too" 65 "$status" "Test Case -[LegacyTests testLate]"
(( $(wc -l <"$tmp/calls") == 1 )) || fail "a late failure was retried: $(cat "$tmp/calls")"
# ...and when the output can't be read, no retry either.
printf '#!/bin/sh\nmkdir "$(dirname "$2")/xcodebuild-output.log"\n' >"$tmp/bin/block-log"
chmod +x "$tmp/bin/block-log"
run IOS_TEST_HANG_RETRIES=1 IOS_HANG_EVIDENCE="$tmp/bin/block-log"
check "the first attempt's output unreadable: not retried" 124 "$status" "not retrying"

# Tests that ran out of their time limit, and nothing else: one retry (IOS_TEST_TIME_LIMIT_RETRIES).
run IOS_TEST_HANG_RETRIES=1 IOS_TEST_TIME_LIMIT_RETRIES=1 FAKE_TEST=limits
check "only time limits: retried once, and the passing retry counts" 0 "$status" "retry 1 of 1"
[[ "$(sed -n 2p "$tmp/calls")" == "test-without-building "*"-resultBundlePath $dir/Unit-retry1.xcresult"* ]] \
  || fail "the time-limit retry was not tests only, into its own bundle: $(cat "$tmp/calls")"
grep -q "ran out of time and were retried" "$tmp/summary" && grep -q -- "- Test slow()" "$tmp/summary" \
  && grep -q -- "- Test slower()" "$tmp/summary" && grep -q "The retry passed" "$tmp/summary" \
  && echo "ok   the job summary says so and names the tests" || fail "summary: $(cat "$tmp/summary")"
grep -q "simctl shutdown" "$tmp/xcrun.calls" && fail "the simulator was shut down before a time-limit retry"
run IOS_TEST_HANG_RETRIES=1 IOS_TEST_TIME_LIMIT_RETRIES=1 FAKE_TEST=limits-and-fail
check "a time limit and a real failure: not retried" 65 "$status"
(( $(wc -l <"$tmp/calls") == 1 )) || fail "a real failure beside time limits was retried: $(cat "$tmp/calls")"
grep -q "retried" "$tmp/summary" && fail "the summary mentions a retry: $(cat "$tmp/summary")"
# Only Swift Testing's own time-limit issue counts: the phrase in a name or a message does not.
run IOS_TEST_HANG_RETRIES=1 IOS_TEST_TIME_LIMIT_RETRIES=1 FAKE_TEST=quoted-limit
check "an expectation that quotes the time-limit text: not retried" 65 "$status"
(( $(wc -l <"$tmp/calls") == 1 )) || fail "a failure quoting the time-limit text was retried: $(cat "$tmp/calls")"
grep -q "retried" "$tmp/summary" && fail "the summary mentions a retry: $(cat "$tmp/summary")"
run IOS_TEST_HANG_RETRIES=1 IOS_TEST_TIME_LIMIT_RETRIES=1 FAKE_TEST=limits-and-crash
check "time limits and a crash: not retried" 65 "$status"
(( $(wc -l <"$tmp/calls") == 1 )) || fail "a crash beside time limits was retried: $(cat "$tmp/calls")"
# A dead test process, then a hang: a passing retry must not hide it.
run IOS_TEST_HANG_RETRIES=1 IOS_TEST_TIME_LIMIT_RETRIES=1 FAKE_TEST=crash-then-hang
check "the test host restarted, then a hang: not retried, the run fails" 65 "$status" "test process: Restarting after unexpected exit"
(( $(wc -l <"$tmp/calls") == 1 )) || fail "a hang after a restarted test host was retried: $(cat "$tmp/calls")"
grep -q "The retry passed" "$tmp/summary" && fail "the summary claims a retry passed: $(cat "$tmp/summary")"
run IOS_TEST_HANG_RETRIES=1 IOS_TEST_TIME_LIMIT_RETRIES=1 FAKE_TEST=program-crash-then-hang
check "a crash, then a hang: not retried, the run fails" 65 "$status" "test process: QuickR (4242) encountered an error (Crash"
(( $(wc -l <"$tmp/calls") == 1 )) || fail "a hang after a crash was retried: $(cat "$tmp/calls")"
# Time limits, then the restart they cause, and a test it cut off: retried, and green only because
# the retry ran every test that had started.
run IOS_TEST_HANG_RETRIES=1 IOS_TEST_TIME_LIMIT_RETRIES=1 FAKE_TEST=cut
check "time limits, then a restart that cut a test off: retried, and a full retry counts" 0 "$status" "4 tests reported a result"
grep -q "ran out of time and were retried" "$tmp/summary" && grep -q "The retry passed" "$tmp/summary" \
  || fail "summary: $(cat "$tmp/summary")"
run IOS_TEST_HANG_RETRIES=1 IOS_TEST_TIME_LIMIT_RETRIES=1 FAKE_TEST=cut-short
check "the retry passes but ran fewer tests than had started: the run fails" 65 "$status" "fewer than the 4 that started"
grep -q "The retry passed" "$tmp/summary" && fail "the summary claims the retry passed: $(cat "$tmp/summary")"
# A restart with no time limit before it is a process that died for another reason.
run IOS_TEST_HANG_RETRIES=1 IOS_TEST_TIME_LIMIT_RETRIES=1 FAKE_TEST=restart-first
check "a restart before any time limit: not retried" 65 "$status"
(( $(wc -l <"$tmp/calls") == 1 )) || fail "a restart before the time limits was retried: $(cat "$tmp/calls")"
grep -q "retried" "$tmp/summary" && fail "the summary mentions a retry: $(cat "$tmp/summary")"
# With no restart, a test that started and never reported is unaccounted for.
run IOS_TEST_HANG_RETRIES=1 IOS_TEST_TIME_LIMIT_RETRIES=1 FAKE_TEST=limits-and-unfinished
check "time limits and a test that never reported: not retried" 65 "$status"
(( $(wc -l <"$tmp/calls") == 1 )) || fail "time limits beside an unfinished test were retried: $(cat "$tmp/calls")"
# A run, or a retry, that executed no test certifies nothing.
run IOS_TEST_HANG_RETRIES=1 IOS_TEST_TIME_LIMIT_RETRIES=1 FAKE_TEST=no-tests
check "status 0 with no test executed: the run fails, naming the plan" 65 "$status" "the Unit plan executed no test"
grep -q "plan executed no test" "$tmp/summary" || fail "summary: $(cat "$tmp/summary")"
run IOS_TEST_HANG_RETRIES=1 IOS_TEST_TIME_LIMIT_RETRIES=1 FAKE_TEST=hang-then-no-tests
check "a hang, then a retry that executed no test: the run fails" 65 "$status" "the Unit plan executed no test"
grep -q "The retry passed" "$tmp/summary" && fail "the summary claims the retry passed: $(cat "$tmp/summary")"
run IOS_TEST_HANG_RETRIES=1 IOS_TEST_TIME_LIMIT_RETRIES=1 FAKE_TEST=limits-then-no-tests
check "time limits, then a retry that executed no test: the run fails" 65 "$status" "the Unit plan executed no test"
run IOS_TEST_HANG_RETRIES=1 IOS_TEST_TIME_LIMIT_RETRIES=1 FAKE_TEST=limits-twice
check "time limits twice: the run fails" 65 "$status"
(( $(wc -l <"$tmp/calls") == 2 )) || fail "time limits twice made $(wc -l <"$tmp/calls") calls, not 2"
grep -q "The retry failed too" "$tmp/summary" && ! grep -q "The retry passed" "$tmp/summary" \
  && echo "ok   the summary says the retry failed" || fail "summary: $(cat "$tmp/summary")"
run IOS_TEST_HANG_RETRIES=1 FAKE_TEST=limits
check "without IOS_TEST_TIME_LIMIT_RETRIES time limits fail at once" 65 "$status"
(( $(wc -l <"$tmp/calls") == 1 )) || fail "time limits were retried without the setting: $(cat "$tmp/calls")"
run IOS_TEST_HANG_RETRIES=1 IOS_TEST_TIME_LIMIT_RETRIES=1 FAKE_TEST=fail
check "a failure with no time limit is not retried" 65 "$status"
(( $(wc -l <"$tmp/calls") == 1 )) || fail "a plain failure was retried: $(cat "$tmp/calls")"

run IOS_TEST_HANG_RETRIES=1 FAKE_TEST=pass
check "a passing run is one call" 0 "$status"
(( $(wc -l <"$tmp/calls") == 1 )) || fail "a passing run made more calls: $(cat "$tmp/calls")"
grep -q "hung" "$tmp/summary" && fail "a passing run's summary mentions a hang: $(cat "$tmp/summary")"
# The phase table: from the start to xcodebuild, to the tests' start, to the final line, to the end.
want="| start | xcodebuild-test |
| xcodebuild-test | Test-run-started |
| Test-run-started | TEST-SUCCEEDED |
| TEST-SUCCEEDED | end-status-0 |"
[[ "$(grep '^| ' "$tmp/summary" | sed -n '3,$p' | sed -E 's/ [0-9]+:[0-9]+ \|$//')" == "$want" ]] \
  && echo "ok   the job summary has the phase table" || fail "phase table: $(cat "$tmp/summary")"
[[ "$out" == *"ios: phases (from, to, min:s):"* ]] || fail "the phases are not in the log: $out"

# IOS_TEST_ACTION picks the action; IOS_SIM_PREBOOT=wait boots first; IOS_CI_DIAG=1 prints the host and its load.
run IOS_TEST_ACTION=test-without-building IOS_SIM_PREBOOT=wait IOS_CI_DIAG=1
check "test-without-building on a booted simulator, with diagnostics" 0 "$status" "ios-diag: host: "
[[ "$(sed -n 1p "$tmp/calls")" == "test-without-building "* ]] || fail "IOS_TEST_ACTION was not used: $(cat "$tmp/calls")"
[[ "$out" == *"finished booting in the background after"* && "$out" == *"ios-diag: "*" load "* ]] || fail "no boot time or load line: $out"
grep -q "| simulator-booted | xcodebuild-test-without-building |" "$tmp/summary" || fail "the boot is not a phase of its own: $(cat "$tmp/summary")"

# hang-evidence.sh: which tests started and never finished, from xcodebuild's output. The host
# slow tools it calls are faked (not ps: limit.pl needs the real one); the parsing is real.
for tool in sample top memory_pressure; do printf '#!/bin/sh\necho "fake %s $*"\n' "$tool" >"$tmp/bin/$tool"; done
printf '#!/bin/sh\nexit 1\n' >"$tmp/bin/pgrep"
chmod +x "$tmp/bin/"*
cat >"$tmp/xcodebuild.log" <<'LOG'
Test Suite 'All tests' started at 2026-12-29 20:11:42.000.
Test Case '-[LegacyTests testOld]' started.
Test Case '-[LegacyTests testOld]' passed (0.010 seconds).
Test Case '-[LegacyTests testStuck]' started.
◇ Test run started.
◇ Suite MagicTapTests started.
◇ Suite LiveActivityTapTests started.
◇ Test theTapIsMagic() started.
◇ Test aTapWritesThroughTheActiveStoreOnceInItsCooldown() started.
✔ Test theTapIsMagic() passed after 0.012 seconds.
✔ Suite MagicTapTests passed after 1.292 seconds.
◇ Test broken() started.
✘ Test broken() failed after 0.2 seconds with 1 issue.
LOG
out="$(PATH="$tmp/bin:/usr/bin:/bin" IOS_WATCHDOG_LOG="$tmp/xcodebuild.log" IOS_WATCHDOG_PHASE=test \
  "$here/../hang-evidence.sh" "$UDID" "$tmp/evidence" 2>&1)"; status=$?
check "hang-evidence.sh collects and exits 0" 0 "$status" "3 started and not finished (of 7 started)"
want="3 started and not finished (of 7 started):
  Test Case -[LegacyTests testStuck]
  Suite LiveActivityTapTests
  Test aTapWritesThroughTheActiveStoreOnceInItsCooldown()"
[[ "$(cat "$tmp/evidence/unfinished-tests.txt")" == "$want" ]] && echo "ok   it names the tests and suites that never finished" \
  || fail "unfinished tests: $(cat "$tmp/evidence/unfinished-tests.txt")"
for f in xcodebuild-tail.log host.txt processes.txt simulator.txt simulator.log collect.log; do
  [[ -s "$tmp/evidence/$f" ]] || fail "hang-evidence.sh left no $f"
done
grep -q "no xcodebuild, QuickR or xctest process found" "$tmp/evidence/collect.log" || fail "a missing process to sample is not recorded"
out="$("$here/../hang-evidence.sh" 2>&1)"; check "hang-evidence.sh without arguments says how to call it" 2 $? "usage:"

(( fails == 0 )) && echo "test hang: all passed" || { echo "test hang: $fails failed"; exit 1; }
