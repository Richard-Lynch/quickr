#!/usr/bin/env bash
# Run a test plan on a simulator. Usage: test.sh <Unit|UI> <simulator name or UDID> [extra args...]
# The result bundle goes to a directory of this run's own,
# ios/build/results/<plan>-<date>-<time>-<random>/<plan>.xcresult (printed first), or to
# IOS_RESULT_BUNDLE when set (a path that mustn't exist yet); no run deletes another's bundle.
# The simulator is held for the run (common.sh sim_hold): shut down afterwards if this run
# booted it, unless another run still uses it or IOS_SIM_KEEP=1.
source "$(dirname "$0")/common.sh"
require_xcode
plan="$1"; udid="$(target_sim_udid "$2")"; shift 2
if [[ -n "${IOS_RESULT_BUNDLE:-}" ]]; then
  result="$IOS_RESULT_BUNDLE"
  [[ ! -e "$result" ]] || die "IOS_RESULT_BUNDLE $result exists already; pick a new path"
  mkdir -p "$(dirname "$result")"
else
  mkdir -p "$BUILD_DIR/results"
  result="$(mktemp -d "$BUILD_DIR/results/$plan-$(date +%Y%m%d-%H%M%S)-XXXXXX")/$plan.xcresult"
fi
runtime="$(xcrun simctl list devices | awk -v id="$udid" '/^-- /{rt=$0} index($0, id){print rt; exit}')"
echo "ios: $plan plan on $udid ${runtime}"
echo "ios: result bundle: $result"
sim_hold "$udid"  # under the simulator cap, before xcodebuild would boot it
# A UI plan types service tokens: no "Save Password?" offer over the screen (common.sh).
if [[ "$plan" != Unit ]]; then
  sim_autofill_off "$udid" || die "could not turn Password AutoFill off on $udid (simctl spawn defaults write);" \
    "iOS would offer to save the typed tokens over the UI tests"
fi
# CI's ~3-core runner starves a hosted run that executes every Swift Testing test of every target
# at once (main-actor suites stalled for minutes). There, cap how many run concurrently in the
# test process (IOS_TEST_PARALLEL_WIDTH, default 4; forwarded through TEST_RUNNER_). Local runs
# keep the default, fully parallel, except ios-check-ci which mirrors CI locally.
if [[ -n "${CI:-}" || -n "${IOS_TEST_PARALLEL_WIDTH:-}" ]]; then
  export TEST_RUNNER_SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH="${IOS_TEST_PARALLEL_WIDTH:-4}"
  echo "ios: at most $TEST_RUNNER_SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH tests at a time in the test process"
fi
# A cold package fetch runs first, under its own long silence limit, so the limits the caller set
# hold for the build and the tests (common.sh).
xcb_fetch_packages
# Phase marks ("<epoch> <what>" lines) for the table at the end; the watchdog adds the tests' starts.
IOS_PHASE_MARKS="$(dirname "$result")/phase-marks"
export IOS_PHASE_MARKS
mark() { echo "$(date +%s) $1" >>"$IOS_PHASE_MARKS"; }
mark start
# IOS_CI_DIAG=1 (CI): what the runner is, and its load every 30 s while this runs (common.sh).
if [[ "${IOS_CI_DIAG:-0}" == 1 ]]; then diag_host; diag_start; fi
# IOS_SIM_PREBOOT (CI): 1 boots the simulator while the build runs, `wait` boots it first.
# Elsewhere sim_hold booted it.
case "${IOS_SIM_PREBOOT:-0}" in
  1) sim_preboot "$udid" ;;
  wait) sim_preboot_wait "$udid" ;;
esac
# A hung test fails after IOS_TEST_ALLOWANCE seconds (default 300; a test may raise its own
# executionTimeAllowance up to IOS_TEST_MAX_ALLOWANCE, default 600) instead of stalling the run.
#
# When the watchdog has to kill a run for silence, hang-evidence.sh first collects what the
# hang looks like into <result's directory>/hang-evidence-<attempt> (IOS_HANG_EVIDENCE picks
# another collector; empty = none).
# run_plan <attempt> <result bundle> <xcodebuild action> [extra args...]
run_plan() {
  local attempt="$1" bundle="$2" action="$3"; shift 3
  mark "xcodebuild-$action"
  local evidence="${IOS_HANG_EVIDENCE-$(dirname "$0")/hang-evidence.sh}" hook=""
  [[ -n "$evidence" ]] && hook="$(printf '%q %q %q' "$evidence" "$udid" "$(dirname "$result")/hang-evidence-$attempt")"
  rm -f "$kill_file" "$raw_log"
  IOS_WATCHDOG_KILL_FILE="$kill_file" IOS_WATCHDOG_KEEP_LOG="$raw_log" IOS_WATCHDOG_MARKS_FILE="$IOS_PHASE_MARKS" IOS_WATCHDOG_ON_HANG="$hook" IOS_WATCHDOG_ON_HANG_SECS="${IOS_WATCHDOG_ON_HANG_SECS:-300}" \
    xcb -destination "id=$udid" -testPlan "$plan" -resultBundlePath "$bundle" \
    -test-timeouts-enabled YES -default-test-execution-time-allowance "${IOS_TEST_ALLOWANCE:-300}" \
    -maximum-test-execution-time-allowance "${IOS_TEST_MAX_ALLOWANCE:-600}" "$@" "$action"
}
# Under CI the simulator is this run's alone, and a hung test host keeps running in it after
# xcodebuild is gone (it is not in xcodebuild's process group), holding the runner's CPU: shut
# the device down, bounded. Elsewhere sim_release decides.
ci_sim_down() {
  [[ -n "${CI:-}" ]] || return 0
  echo "ios: shutting down simulator $udid after the hang" >&2
  perl -e 'alarm shift; exec @ARGV' "${IOS_SIM_SHUTDOWN_TIMEOUT:-120}" xcrun simctl shutdown "$udid" >&2 \
    || warn "simulator $udid did not shut down; what the hung run left in it may still be running"
}
kill_file="$(dirname "$result")/watchdog-kill"
raw_log="$(dirname "$result")/xcodebuild-output.log"
# IOS_TEST_ACTION picks xcodebuild's action: test (default), or build-for-testing and
# test-without-building for a build kept between runs (ios-diag.yml).
status=0
run_plan 1 "$result" "${IOS_TEST_ACTION:-test}" "$@" || status=$?
sim_preboot_stop
# A run killed for silence with its tests running is retried, IOS_TEST_HANG_RETRIES times (default
# 0; CI sets 1): the tests only, on the build that is there, into a result bundle of its own. A
# hang that is a flake then costs minutes instead of the run. A hang in a run where a test had
# already failed is final: a passing retry would hide that failure (xcodebuild's whole output is
# read for it, also what came while the evidence was collected).
#
# A run whose every failure is a test that ran out of its time limit is retried the same way,
# IOS_TEST_TIME_LIMIT_RETRIES times (default 0; ios.yml sets 1 while its runner is starved,
# https://github.com/Richard-Lynch/quickr/issues/475). Any other failure with them is final.
# Both kinds share the count: with each at 1, the tests run twice at most.
summary() { [[ -z "${GITHUB_STEP_SUMMARY:-}" ]] || printf "$@" >>"$GITHUB_STEP_SUMMARY"; }
tries=0
while (( status != 0 )); do
  if (( status == 124 )) && [[ "$(cat "$kill_file" 2>/dev/null)" == test-silence ]]; then
    ci_sim_down
    (( tries < ${IOS_TEST_HANG_RETRIES:-0} )) || break
    if ! failed="$(python3 "$(dirname "$0")/unfinished-tests.py" --failed "$raw_log")"; then
      warn "could not read $raw_log to see whether a test failed before the hang: not retrying"
      break
    fi
    if [[ -n "$failed" ]]; then
      note="the $plan plan hung after these tests had failed, so it is not retried:"
      echo "ios: $note" >&2
      sed 's/^/  /' <<<"$failed" >&2
      summary '### iOS tests failed, then hung\n\n%s\n\n%s\n\n' "$note" "$(sed 's/^/- /' <<<"$failed")"
      status=65
      break
    fi
    tries=$((tries + 1))
    title="iOS tests hung and were retried"
    note="the $plan plan hung with its tests running and was killed by the watchdog; retry $tries of ${IOS_TEST_HANG_RETRIES} (tests only, same build). Evidence: $(dirname "$result")/hang-evidence-$tries"
    names=""
  elif (( status != 124 && tries < ${IOS_TEST_TIME_LIMIT_RETRIES:-0} )); then
    if ! names="$(python3 "$(dirname "$0")/unfinished-tests.py" --only-time-limits "$raw_log")"; then
      warn "could not read $raw_log to see why the tests failed: not retrying"
      break
    fi
    [[ -n "$names" ]] || break
    tries=$((tries + 1))
    title="iOS tests ran out of time and were retried"
    note="every failure of the $plan plan was a test that ran out of its time limit; retry $tries of ${IOS_TEST_TIME_LIMIT_RETRIES} (tests only, same build). The tests:"
  else
    break
  fi
  echo "ios: $note" >&2
  [[ -z "$names" ]] || sed 's/^/  /' <<<"$names" >&2
  [[ -n "${GITHUB_ACTIONS:-}" ]] && echo "::warning title=$title::$note ${names//$'\n'/, }"
  summary '### %s\n\n%s\n\n' "$title" "$note"
  [[ -z "$names" ]] || summary '%s\n\n' "$(sed 's/^/- /' <<<"$names")"
  status=0
  run_plan $((tries + 1)) "${result%.xcresult}-retry$tries.xcresult" test-without-building "$@" || status=$?
  if (( status == 0 )); then summary 'The retry passed.\n\n'; else summary 'The retry failed too (status %s).\n\n' "$status"; fi
done
diag_stop
mark "end-status-$status"
# How long each phase took, from the marks: to the log, and to the job summary under Actions.
phases="$(sort -s -n -k1,1 "$IOS_PHASE_MARKS" | awk '
  NR > 1 { printf "| %s | %s | %d:%02d |\n", was, $2, ($1 - at) / 60, ($1 - at) % 60 }
  { at = $1; was = $2 }')"
printf 'ios: phases (from, to, min:s):\n%s\n' "$phases" >&2
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  printf '### iOS %s plan: phases\n\n| From | To | min:s |\n| --- | --- | --- |\n%s\n\n' "$plan" "$phases" >>"$GITHUB_STEP_SUMMARY"
fi
exit "$status"
