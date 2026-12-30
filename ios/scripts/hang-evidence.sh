#!/usr/bin/env bash
# Collects what a hung test run looks like, before the watchdog kills it: test.sh sets this as
# the watchdog's hang hook (IOS_WATCHDOG_ON_HANG), and CI uploads the directory.
# Usage: hang-evidence.sh <simulator UDID> <output directory>
# Reads IOS_WATCHDOG_LOG (xcodebuild's output so far) and IOS_WATCHDOG_PHASE when set.
#
# Into the directory:
#   unfinished-tests.txt  tests and suites that started and never reported a result
#   xcodebuild-tail.log   the last 300 lines xcodebuild printed
#   host.txt              load, memory pressure and the busiest processes on the Mac
#   processes.txt         every process (the simulator's run on the host too)
#   simulator.txt         the device's state, and what launchd has running in it (the test
#                         host app and its pid, if it launched)
#   sample-<name>-<pid>.txt  3 s stack samples of xcodebuild, the test host and xctest
#   simulator.log         the device's unified log for the last minutes
#   collect.log           each step with its status, so a step that failed or ran out of time
#                         shows here instead of leaving a silent gap
# Every step has a time limit of its own: the Mac may be barely responsive. A step that fails
# is recorded and the rest still run; the status is non-zero only when nothing can be written.
set -uo pipefail
udid="${1:-}"; out="${2:-}"
[[ -n "$udid" && -n "$out" ]] || { echo "usage: hang-evidence.sh <simulator UDID> <output directory>" >&2; exit 2; }
mkdir -p "$out" || { echo "ios: hang-evidence: cannot create $out" >&2; exit 1; }
limit="$(cd "$(dirname "$0")" && pwd)/limit.pl"
[[ -f "$limit" ]] || { echo "ios: hang-evidence: $limit is missing" >&2; exit 1; }
log="${IOS_WATCHDOG_LOG:-}"
echo "ios: collecting hang evidence into $out (phase: ${IOS_WATCHDOG_PHASE:-unknown})" >&2

# step <seconds> <file> <command...>: the command's output into <file>, its status into collect.log.
step() {
  local secs="$1" file="$2" status=0; shift 2
  IOS_LIMIT_GRACE_SECS=3 perl "$limit" "$secs" "$@" >>"$out/$file" 2>&1 || status=$?
  echo "$(date -u +%H:%M:%S) status $status ($secs s limit): $* > $file" >>"$out/collect.log"
}

if [[ -n "$log" && -f "$log" ]]; then
  tail -n 300 "$log" >"$out/xcodebuild-tail.log"
  step 20 unfinished-tests.txt python3 "$(dirname "$limit")/unfinished-tests.py" "$log"
  cat "$out/unfinished-tests.txt" >&2
else
  echo "no IOS_WATCHDOG_LOG: unfinished tests and xcodebuild's tail not collected" >>"$out/collect.log"
fi

step 15 host.txt uptime
step 15 host.txt memory_pressure -Q
step 15 host.txt vm_stat
step 30 host.txt top -l 1 -n 20 -o cpu -stats pid,command,cpu,mem,state,time
step 20 processes.txt ps -axo pid,ppid,stat,%cpu,%mem,rss,etime,command
step 30 simulator.txt xcrun simctl list devices
step 30 simulator.txt xcrun simctl spawn "$udid" launchctl list

# The processes that matter: xcodebuild (does it drain the tests' output?), the test host app
# and any xctest runner. At most 6, 3 s each.
pids="$( { pgrep -x xcodebuild; pgrep -f '\.app/QuickR$'; pgrep -x xctest; pgrep -f 'QuickR.*\.xctest'; } 2>/dev/null | sort -un | head -n 6)"
[[ -n "$pids" ]] || echo "no xcodebuild, QuickR or xctest process found to sample" >>"$out/collect.log"
for p in $pids; do
  name="$(ps -o comm= -p "$p" 2>/dev/null | sed 's|.*/||; s|[^A-Za-z0-9._-]|_|g')"
  step 20 "sample-${name:-process}-$p.txt" sample "$p" 3 -mayDie
done

step 90 simulator.log xcrun simctl spawn "$udid" log show --last 8m --style compact \
  --predicate 'process == "QuickR" OR process == "xctest" OR process == "testmanagerd" OR process == "SpringBoard" OR process == "runningboardd" OR process == "backboardd"'

echo "ios: hang evidence collected:" >&2
cat "$out/collect.log" >&2
exit 0
