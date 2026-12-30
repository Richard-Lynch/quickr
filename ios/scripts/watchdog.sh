#!/usr/bin/env bash
# Runs a command (stdout and stderr merged onto stdout) and kills it when it hangs:
# - no output at all, not even part of a line, for IOS_WATCHDOG_SILENCE_MIN minutes
#   (default 20); call sites with long silent phases (package resolution) raise it,
# - with IOS_WATCHDOG_TEST_SILENCE_MIN set: no output for that many minutes once the tests are
#   running, that is from the first line a test process prints ("Test run started" from
#   Swift Testing, "Test Suite '…' started" from XCTest). A hung test is then killed on this
#   limit, however long the one above is for the build and the simulator's boot before it, or
# - it printed xcodebuild's final line ("** TEST SUCCEEDED **", "** BUILD FAILED **", …) and
#   is still running IOS_WATCHDOG_GRACE_SECS seconds later (default 60), whatever it prints
#   after: xcodebuild sometimes never exits once the tests have finished.
# IOS_WATCHDOG=0 runs the command plainly.
#
# The output goes to a file that is copied to stdout by byte offset, so activity is measured
# in bytes (a partial line counts) and nothing depends on `read -t`, which on macOS bash 3.2
# drops partial lines and reports a timeout like EOF.
#
# The command runs in its own process group (stdin from /dev/null). When it exits, or is
# killed, the whole group is ended (TERM, then KILL), so no helper it started outlives it.
# Simulators are not in the group (CoreSimulator, under launchd, runs them) and are left alone.
#
# Exits with the command's own status. When it had to kill: the status the final line reports
# (0 for SUCCEEDED, 65 like xcodebuild for FAILED), or 124 (as timeout(1)) after silence. A
# limit that is not a whole number is refused before the command starts (exit 2).
# Interrupted: 130 (INT) or 143 (TERM), after passing that signal on.
#
# Before a kill for silence, IOS_WATCHDOG_ON_HANG (a command line, run by bash) gets up to
# IOS_WATCHDOG_ON_HANG_SECS seconds (default 240) while the hung processes are still there to
# be sampled; it sees IOS_WATCHDOG_PHASE (test or build), IOS_WATCHDOG_LOG (the output so far,
# a file) and IOS_WATCHDOG_PID. Its own output goes to stderr and its status is ignored.
# IOS_WATCHDOG_KILL_FILE, when set, is written on a kill with why: `test-silence`, `silence`
# or `final`. The caller reads it to tell a hung test from a hung build (test.sh retries one).
# IOS_WATCHDOG_MARKS_FILE, when set, gets a line "<epoch seconds> <what>" each time the output
# shows a test process starting ("Test run started") or xcodebuild's final line, so the caller
# can say how long each phase took (to the poll interval; test.sh's phase table).
# IOS_WATCHDOG_KEEP_LOG, when set, gets a copy of everything the command printed, also what
# came while the hook ran, once the command is gone.
#
# Every IOS_WATCHDOG_HEARTBEAT_SECS (default 60; 0 = off) it prints a liveness line to stderr,
# "ios: still running xcodebuild: 120s, 3.4 MB of output, last output 2s ago", whatever the
# output: xcbeautify --quiet hides nearly all of a healthy run, so a CI log would otherwise
# look stalled, and "last output" tells a busy run from a silent one.
# Usage: watchdog.sh <command> [args...]
set -uo pipefail

if [[ "${IOS_WATCHDOG:-1}" == 0 ]]; then
  exec "$@" 2>&1
fi

# A limit that is not a whole number would be read as 0, or as a variable's name: refuse it.
for limit in IOS_WATCHDOG_SILENCE_MIN IOS_WATCHDOG_SILENCE_SECS IOS_WATCHDOG_TEST_SILENCE_MIN IOS_WATCHDOG_TEST_SILENCE_SECS; do
  [[ "${!limit:-}" =~ ^[0-9]*$ ]] && continue
  echo "ios: watchdog: $limit must be a whole number, not '${!limit}'" >&2
  exit 2
done
silence=$(( ${IOS_WATCHDOG_SILENCE_MIN:-20} * 60 ))
# Tests use seconds.
[[ -n "${IOS_WATCHDOG_SILENCE_SECS:-}" ]] && silence="$IOS_WATCHDOG_SILENCE_SECS"
# The limit once the tests are running; empty = the same limit throughout.
test_silence=""
[[ -n "${IOS_WATCHDOG_TEST_SILENCE_MIN:-}" ]] && test_silence=$(( IOS_WATCHDOG_TEST_SILENCE_MIN * 60 ))
[[ -n "${IOS_WATCHDOG_TEST_SILENCE_SECS:-}" ]] && test_silence="$IOS_WATCHDOG_TEST_SILENCE_SECS"
grace="${IOS_WATCHDOG_GRACE_SECS:-60}"
poll="${IOS_WATCHDOG_POLL_SECS:-1}"
heartbeat="${IOS_WATCHDOG_HEARTBEAT_SECS:-60}"
name="${1##*/}"
command -v perl >/dev/null || { echo "ios: watchdog needs perl (to give the command its own process group)" >&2; exit 127; }

dir="$(mktemp -d "${TMPDIR:-/tmp}/quickr-watchdog.XXXXXX")"
trap 'rm -rf "$dir"' EXIT
log="$dir/log"
: >"$log"
# setpgrp(0, 0): a process group of its own, whose id is the command's pid.
perl -e 'setpgrp(0, 0); exec { $ARGV[0] } @ARGV or die "watchdog: cannot run $ARGV[0]: $!\n"' "$@" \
  </dev/null >"$log" 2>&1 &
pid=$!

# Ends the command's whole process group, if anything of it is left: the signal, then KILL
# after 5 s.
stop_group() {
  kill "-${1:-TERM}" -- "-$pid" 2>/dev/null || return 0
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    kill -0 -- "-$pid" 2>/dev/null || return 0
    sleep 0.5
  done
  kill -KILL -- "-$pid" 2>/dev/null
  return 0
}

sent=0        # bytes of the log already copied to stdout
final=""      # SUCCEEDED or FAILED once the final line was seen
final_at=0
testing=0     # 1 once a test process has printed its first line
# The last 120 bytes seen so far (longer than any final line), so a final line split across
# any number of polls is still found.
carry=""
# Copies what the log gained since the last call to stdout and looks for the final line, and
# for the first line of a test process, in it.
# Fails when nothing new arrived.
pump() {
  local size chunk="$dir/chunk" match
  size=$(wc -c <"$log" | tr -d ' ')
  (( size > sent )) || return 1
  tail -c "+$((sent + 1))" "$log" | head -c "$((size - sent))" >"$chunk"
  cat "$chunk"
  sent=$size
  if [[ -z "$final" ]]; then
    match="$( { printf '%s' "$carry"; cat "$chunk"; } | grep -Eo '\*\* [A-Z ]*(SUCCEEDED|FAILED) \*\*' | tail -1)"
    if [[ -n "$match" ]]; then
      [[ "$match" == *SUCCEEDED* ]] && final=SUCCEEDED || final=FAILED
      final_at=$SECONDS
    fi
  fi
  if [[ -n "${IOS_WATCHDOG_MARKS_FILE:-}" ]]; then
    # One mark per occurrence in this chunk (a marker split across two polls is missed).
    grep -Eo 'Test run started|\*\* [A-Z ]*(SUCCEEDED|FAILED) \*\*' "$chunk" | tr -d '*' | sed 's/^ *//; s/ *$//; s/ /-/g' \
      | while read -r what; do echo "$(date +%s) $what"; done >>"$IOS_WATCHDOG_MARKS_FILE"
  fi
  if [[ -n "$test_silence" ]] && (( !testing )); then
    # Counted, not `grep -q`: that stops reading at the first match, and under pipefail the
    # writer's SIGPIPE would then turn a match into a failure.
    match="$( { printf '%s' "$carry"; cat "$chunk"; } | grep -Ec "Test run started|Test Suite '[^']*' started")"
    (( ${match:-0} > 0 )) && testing=1
  fi
  carry="$( { printf '%s' "$carry"; cat "$chunk"; } | tail -c 120)"
  return 0
}

# Copies the rest of the output, ends the group, reaps the command and exits with $1.
finish() {
  pump || true
  stop_group TERM
  wait "$pid" 2>/dev/null
  if [[ -n "${IOS_WATCHDOG_KEEP_LOG:-}" ]]; then
    cp "$log" "$IOS_WATCHDOG_KEEP_LOG" || echo "ios: watchdog: could not keep the output in $IOS_WATCHDOG_KEEP_LOG" >&2
  fi
  rm -rf "$dir"
  exit "$1"
}

# Records why the command is being killed ($1), then, for a silence kill, lets the caller's
# hook look at the hung processes before they go.
killing() {
  [[ -n "${IOS_WATCHDOG_KILL_FILE:-}" ]] && echo "$1" >"$IOS_WATCHDOG_KILL_FILE"
  [[ "$1" != final && -n "${IOS_WATCHDOG_ON_HANG:-}" ]] || return 0
  local phase=build
  [[ "$1" == test-silence ]] && phase="test"
  pump || true
  echo "ios: watchdog: running the hang hook before the kill (at most ${IOS_WATCHDOG_ON_HANG_SECS:-240}s)" >&2
  IOS_WATCHDOG_PHASE="$phase" IOS_WATCHDOG_LOG="$log" IOS_WATCHDOG_PID="$pid" \
    perl "$(dirname "$0")/limit.pl" "${IOS_WATCHDOG_ON_HANG_SECS:-240}" bash -c "$IOS_WATCHDOG_ON_HANG" </dev/null >&2 \
    || echo "ios: watchdog: the hang hook ended with status $? (ignored)" >&2
}

# A background job ignores SIGINT, so a Ctrl-C (or a CI cancel's TERM) is passed on.
trap 'stop_group INT; finish 130' INT
trap 'stop_group TERM; finish 143' TERM

last=$SECONDS
started=$SECONDS
beat=$SECONDS
while kill -0 "$pid" 2>/dev/null; do
  sleep "$poll"
  pump && last=$SECONDS
  if (( heartbeat > 0 && SECONDS - beat >= heartbeat )); then
    beat=$SECONDS
    echo "ios: still running $name: $((SECONDS - started))s, $(awk -v b="$sent" 'BEGIN { printf (b >= 1048576 ? "%.1f MB" : "%d KB"), (b >= 1048576 ? b / 1048576 : b / 1024) }') of output, last output $((SECONDS - last))s ago" >&2
  fi
  kill -0 "$pid" 2>/dev/null || break
  # The final line's deadline holds even while output continues.
  if [[ -n "$final" ]] && (( SECONDS - final_at >= grace )); then
    echo "ios: watchdog killed $name: still running ${grace}s after its final line (** … $final **)" >&2
    killing final
    [[ "$final" == SUCCEEDED ]] && finish 0 || finish 65
  fi
  if (( testing )); then
    if (( SECONDS - last >= test_silence )); then
      echo "ios: watchdog killed $name: no output for ${test_silence}s with the tests running (IOS_WATCHDOG_TEST_SILENCE_MIN)" >&2
      killing test-silence
      finish 124
    fi
  elif (( SECONDS - last >= silence )); then
    echo "ios: watchdog killed $name: no output for ${silence}s (IOS_WATCHDOG_SILENCE_MIN)" >&2
    killing silence
    finish 124
  fi
done
wait "$pid"
status=$?
# Anything it left running in its group goes with it.
finish "$status"
