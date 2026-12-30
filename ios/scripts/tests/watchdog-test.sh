#!/usr/bin/env bash
# Tests for watchdog.sh with fake commands.
set -uo pipefail
wd="$(cd "$(dirname "$0")/.." && pwd)/watchdog.sh"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/quickr-wdtest.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT
fails=0
fail() { echo "FAIL $*"; fails=$((fails + 1)); }
check() {  # check <name> <expected status> <actual status> [output must contain]
  if [[ "$3" == "$2" && ( -z "${4:-}" || "$out" == *"$4"* ) ]]; then echo "ok   $1"
  else fail "$1: status $3 (want $2); output: $out"; fi
}
alive() { kill -0 "$(cat "$1")" 2>/dev/null; }

out="$("$wd" bash -c 'echo one; echo two >&2; exit 3' 2>&1)"; check "passes output and status through" 3 $? "two"

out="$("$wd" bash -c 'printf "no newline at the end"' 2>&1)"
check "keeps a last line without a newline" 0 $? "no newline at the end"

out="$(IOS_WATCHDOG_SILENCE_SECS=3 "$wd" bash -c 'echo started; sleep 30' 2>&1)"
check "kills after silence with 124" 124 $? "watchdog killed bash: no output for 3s"

# A partial line is output too: dots every second, never a newline, for 6 s.
out="$(IOS_WATCHDOG_SILENCE_SECS=3 "$wd" bash -c 'for i in 1 2 3 4 5 6; do printf .; sleep 1; done; echo end' 2>&1)"
check "partial-line progress counts as activity" 0 $? "......end"

# ...and a partial line followed by silence is still silence.
out="$(IOS_WATCHDOG_SILENCE_SECS=3 "$wd" bash -c 'printf "Resolving pack"; sleep 30' 2>&1)"
check "a partial line, then silence, is killed (and the partial line shown)" 124 $? "Resolving pack"

start=$SECONDS
out="$(IOS_WATCHDOG_GRACE_SECS=2 "$wd" bash -c 'echo "** TEST SUCCEEDED **"; sleep 30' 2>&1)"
check "kills a hang after a SUCCEEDED final line, status 0" 0 $? "after its final line"
(( SECONDS - start < 15 )) || fail "the grace kill took $((SECONDS - start))s"

out="$(IOS_WATCHDOG_GRACE_SECS=2 "$wd" bash -c 'echo "** TEST FAILED **"; sleep 30' 2>&1)"
check "kills a hang after a FAILED final line, status 65" 65 $? "watchdog killed"

# A final line that arrives in three pieces, each in its own poll, still counts.
out="$(IOS_WATCHDOG_GRACE_SECS=2 IOS_WATCHDOG_POLL_SECS=0.5 "$wd" bash -c \
  'printf "** TEST "; sleep 1.2; printf "SUCC"; sleep 1.2; printf "EEDED **\n"; sleep 30' 2>&1)"
check "a final line split across three polls is found" 0 $? "after its final line"

# Output after the final line doesn't move its deadline.
start=$SECONDS
out="$(IOS_WATCHDOG_GRACE_SECS=3 "$wd" bash -c 'echo "** TEST SUCCEEDED **"; while :; do echo diag; sleep 1; done' 2>&1)"
check "output after the final line doesn't extend its deadline" 0 $? "after its final line"
(( SECONDS - start < 15 )) || fail "chatter after the final line kept it alive $((SECONDS - start))s"

# The whole process group goes: a grandchild that outlives its parent, on a normal exit...
out="$("$wd" bash -c '(bash -c "echo \$\$ > '"$tmp"'/gc1; exec sleep 60") & sleep 1; echo done' 2>&1)"
check "a clean exit returns at once despite a leftover helper" 0 $? "done"
sleep 1
alive "$tmp/gc1" && fail "a grandchild survived the command's normal exit"

# ...and when the watchdog kills, even a grandchild that ignores TERM.
out="$(IOS_WATCHDOG_SILENCE_SECS=2 "$wd" bash -c '(trap "" TERM; bash -c "trap \"\" TERM; echo \$\$ > '"$tmp"'/gc2; sleep 60") & sleep 60' 2>&1)"
check "kills after silence with a TERM-ignoring grandchild" 124 $?
sleep 1
alive "$tmp/gc2" && fail "a TERM-ignoring grandchild survived the kill"

# A TERM to the watchdog is passed on and gives 143.
"$wd" bash -c 'echo $$ > '"$tmp"'/child; sleep 60' >/dev/null 2>&1 &
w=$!
for _ in 1 2 3 4 5 6 7 8 9 10; do [[ -s "$tmp/child" ]] && break; sleep 0.5; done
kill -TERM "$w"; wait "$w"; status=$?
out=""; check "TERM gives 143" 143 "$status"
sleep 1
alive "$tmp/child" && fail "the command survived a TERM to the watchdog"

out="$(IOS_WATCHDOG=0 IOS_WATCHDOG_SILENCE_SECS=1 "$wd" bash -c 'sleep 2; echo plain; exit 4' 2>&1)"
check "IOS_WATCHDOG=0 runs it plainly" 4 $? "plain"

out="$("$wd" bash -c 'echo "** TEST SUCCEEDED **"; exit 0' 2>&1)"
check "exits normally right after its final line" 0 $?
[[ "$out" != *watchdog* ]] || fail "a watchdog message on a clean exit"

# Streaming: a line shows up downstream within about 2 s while the command is still running.
# shows <file> <text> <pid>: waits up to 2.5 s for <text> in <file>; fails if it doesn't come
# or <pid> (the command) is already gone.
shows() {
  local i
  for i in 1 2 3 4 5; do
    sleep 0.5
    if grep -q "$2" "$1" 2>/dev/null; then kill -0 "$3" 2>/dev/null; return; fi
  done
  return 1
}
lb="$(cd "$(dirname "$0")/.." && pwd)/linebuffered.py"
"$wd" bash -c 'echo first-line; sleep 8' >"$tmp/raw.out" 2>&1 &
p=$!
shows "$tmp/raw.out" first-line "$p" && echo "ok   the watchdog streams a line within 2 s" \
  || fail "the watchdog held a line back: $(cat "$tmp/raw.out")"
wait "$p"

# A program that block-buffers a pipe (as xcbeautify does) streams through linebuffered.py.
buffered='import sys, time
for line in sys.stdin:
    print("seen " + line, end="")'
"$wd" bash -c 'echo first-line; sleep 8' | "$lb" python3 -c "$buffered" >"$tmp/lb.out" 2>&1 &
p=$!
shows "$tmp/lb.out" "seen first-line" "$p" && echo "ok   a block-buffering filter streams through linebuffered.py" \
  || fail "linebuffered.py held a line back: $(cat "$tmp/lb.out")"
wait "$p"
"$wd" bash -c 'echo first-line; sleep 4' | python3 -c "$buffered" >"$tmp/nolb.out" 2>&1 &
p=$!
shows "$tmp/nolb.out" "seen first-line" "$p" && fail "the control should have buffered (the test proves nothing)" \
  || echo "ok   (control: without it the same filter holds the line back)"
wait "$p"

if command -v xcbeautify >/dev/null; then
  "$wd" bash -c "echo \"Test Case '-[QuickRTests.T testA]' passed (0.100 seconds).\"; sleep 8" \
    | "$lb" xcbeautify >"$tmp/xcb.out" 2>&1 &
  p=$!
  shows "$tmp/xcb.out" testA "$p" && echo "ok   xcbeautify's lines stream within 2 s" \
    || fail "xcbeautify held a line back: $(cat "$tmp/xcb.out")"
  wait "$p"
fi

out="$(echo hi | "$lb" bash -c 'cat; exit 5' 2>&1)"
check "linebuffered.py keeps plain newlines and the exit status" 5 $? "hi"
[[ "$out" != *$'\r'* ]] || fail "linebuffered.py turned newlines into CRLF"

# linebuffered.py passes INT and TERM on, reaps the command and exits 128 + N.
# lbsig <signal> <child script> <name>: starts linebuffered.py, signals it once the child
# wrote its pid, then sets status and checks the child is gone.
lbsig() {
  rm -f "$tmp/lbchild"
  "$lb" bash -c "echo \$\$ > $tmp/lbchild; $2" </dev/null >/dev/null 2>&1 &
  local w=$! i
  for i in 1 2 3 4 5 6 7 8 9 10; do [[ -s "$tmp/lbchild" ]] && break; sleep 0.3; done
  kill "-$1" "$w"; wait "$w"; status=$?
  sleep 0.5
  alive "$tmp/lbchild" && fail "$3: the command survived"
}
lbsig TERM "exec sleep 60" "TERM"; out=""; check "linebuffered.py: TERM reaches the command, exit 143" 143 "$status"
lbsig INT "exec sleep 60" "INT"; out=""; check "linebuffered.py: INT reaches the command, exit 130" 130 "$status"
start=$SECONDS
lbsig TERM 'trap "" TERM; sleep 60' "TERM-ignoring"
out=""; check "linebuffered.py: a command ignoring TERM is killed after 5 s" 137 "$status"
(( SECONDS - start < 15 )) || fail "the TERM-ignoring command took $((SECONDS - start))s to go"
out="$("$lb" bash -c 'kill -TERM $$' 2>&1)"
check "linebuffered.py: a command ended by a signal gives 128 + N" 143 $?

out="$(IOS_WATCHDOG_HEARTBEAT_SECS=2 "$wd" bash -c 'printf 12345; sleep 5' 2>&1)"
check "a heartbeat while it runs" 0 $? "ios: still running bash:"
[[ "$out" == *"KB of output, last output"* ]] || fail "the heartbeat names output and last activity: $out"

# The test-phase limit (IOS_WATCHDOG_TEST_SILENCE_*): it holds from a test process's first line,
# whatever the limit before it. The hang CI saw: the tests start, then nothing, under a 40 min
# limit (https://github.com/Richard-Lynch/quickr/issues/429).
start=$SECONDS
out="$(IOS_WATCHDOG_SILENCE_MIN=40 IOS_WATCHDOG_TEST_SILENCE_SECS=3 "$wd" bash -c \
  'echo Compiling; echo "◇ Test run started."; sleep 60' 2>&1)"
check "a hang once the tests run is killed on the test limit, under a 40 min build limit" 124 $? \
  "no output for 3s with the tests running (IOS_WATCHDOG_TEST_SILENCE_MIN)"
(( SECONDS - start < 20 )) || fail "the test-phase kill took $((SECONDS - start))s"

out="$(IOS_WATCHDOG_SILENCE_MIN=40 IOS_WATCHDOG_TEST_SILENCE_SECS=3 "$wd" bash -c \
  "echo \"Test Suite 'All tests' started at 2026-12-29 22:13:57.976.\"; sleep 60" 2>&1)"
check "XCTest's first line starts the test phase too" 124 $? "with the tests running"

# Before the tests the build's limit holds, not the shorter test one: 5 s of quiet (a fetch, the
# simulator's boot) passes under a 2 s test limit.
out="$(IOS_WATCHDOG_SILENCE_SECS=20 IOS_WATCHDOG_TEST_SILENCE_SECS=2 "$wd" bash -c \
  'echo "Resolve Package Graph"; sleep 5; echo "◇ Test run started."; echo "** TEST SUCCEEDED **"' 2>&1)"
check "quiet before the tests is under the build limit, not the test limit" 0 $? "TEST SUCCEEDED"

out="$(IOS_WATCHDOG_SILENCE_SECS=3 IOS_WATCHDOG_TEST_SILENCE_SECS=60 "$wd" bash -c 'echo "Resolve Package Graph"; sleep 60' 2>&1)"
check "a hang before the tests is still killed on the build limit" 124 $? "no output for 3s (IOS_WATCHDOG_SILENCE_MIN)"

# Once the tests run only the test limit counts, also when it is the longer one.
out="$(IOS_WATCHDOG_SILENCE_SECS=2 IOS_WATCHDOG_TEST_SILENCE_SECS=20 "$wd" bash -c \
  'echo "◇ Test run started."; sleep 5; echo "Suite A passed"' 2>&1)"
check "with the tests running the build limit no longer applies" 0 $? "Suite A passed"

# Output keeps a test run alive: a line every second for 6 s under a 3 s test limit.
out="$(IOS_WATCHDOG_TEST_SILENCE_SECS=3 "$wd" bash -c \
  'echo "◇ Test run started."; for i in 1 2 3 4 5 6; do echo "Suite $i passed"; sleep 1; done' 2>&1)"
check "a test run that keeps printing is left alone" 0 $? "Suite 6 passed"

out="$(IOS_WATCHDOG_SILENCE_SECS=60 IOS_WATCHDOG_TEST_SILENCE_SECS=3 IOS_WATCHDOG_POLL_SECS=0.5 "$wd" bash -c \
  'printf "◇ Test run "; sleep 1.2; printf "started.\n"; sleep 60' 2>&1)"
check "a first test line split across polls starts the test phase" 124 $? "with the tests running"

# The first test line early in a large burst of output (more than a pipe holds) is still seen.
out="$(IOS_WATCHDOG_SILENCE_SECS=60 IOS_WATCHDOG_TEST_SILENCE_SECS=3 "$wd" bash -c \
  'echo "◇ Test run started."; head -c 300000 /dev/zero | tr "\0" "x"; echo; sleep 60' 2>&1)"
check "a first test line at the head of 300 KB of output starts the test phase" 124 $? "with the tests running"

# Without the test limit nothing changes: one limit throughout.
out="$(IOS_WATCHDOG_SILENCE_SECS=3 "$wd" bash -c 'echo "◇ Test run started."; sleep 60' 2>&1)"
check "no test limit set: the one limit holds throughout" 124 $? "no output for 3s (IOS_WATCHDOG_SILENCE_MIN)"

out="$(IOS_WATCHDOG_TEST_SILENCE_MIN=five "$wd" bash -c 'echo ran' 2>&1)"
check "a limit that is not a number is refused, naming it" 2 $? "IOS_WATCHDOG_TEST_SILENCE_MIN must be a whole number, not 'five'"
[[ "$out" != *ran* ]] || fail "the command ran despite a bad limit"

# The hang hook (IOS_WATCHDOG_ON_HANG) runs before a silence kill, while the command is still
# there, and is told the phase and where the output so far is; IOS_WATCHDOG_KILL_FILE gets why.
rm -f "$tmp/hook" "$tmp/why"
out="$(IOS_WATCHDOG_SILENCE_SECS=60 IOS_WATCHDOG_TEST_SILENCE_SECS=2 IOS_WATCHDOG_KILL_FILE="$tmp/why" \
  IOS_WATCHDOG_ON_HANG="kill -0 \$IOS_WATCHDOG_PID && echo \"\$IOS_WATCHDOG_PHASE alive \$(grep -c started \"\$IOS_WATCHDOG_LOG\")\" >$tmp/hook; echo hook-ran" \
  "$wd" bash -c 'echo "◇ Test run started."; sleep 60' 2>&1)"
check "the hang hook runs before a test-phase kill" 124 $? "hook-ran"
[[ "$(cat "$tmp/hook" 2>/dev/null)" == "test alive 1" ]] || fail "the hook did not see the live command and its output: $(cat "$tmp/hook" 2>&1)"
[[ "$(cat "$tmp/why" 2>/dev/null)" == test-silence ]] || fail "the kill file does not say test-silence: $(cat "$tmp/why" 2>&1)"
out="$(IOS_WATCHDOG_SILENCE_SECS=2 IOS_WATCHDOG_KILL_FILE="$tmp/why" IOS_WATCHDOG_ON_HANG='echo "phase=$IOS_WATCHDOG_PHASE"' \
  "$wd" bash -c 'echo Compiling; sleep 60' 2>&1)"
check "a hang before the tests: the hook is told build" 124 $? "phase=build"
[[ "$(cat "$tmp/why")" == silence ]] || fail "the kill file does not say silence: $(cat "$tmp/why")"
start=$SECONDS
out="$(IOS_WATCHDOG_SILENCE_SECS=2 IOS_WATCHDOG_ON_HANG_SECS=2 IOS_LIMIT_GRACE_SECS=1 IOS_WATCHDOG_ON_HANG='sleep 60' \
  "$wd" bash -c 'echo Compiling; sleep 60' 2>&1)"
check "a hook that hangs itself is stopped and the kill goes ahead" 124 $? "the hang hook ended with status 124 (ignored)"
(( SECONDS - start < 25 )) || fail "a hung hook held the kill for $((SECONDS - start))s"
rm -f "$tmp/why"
out="$(IOS_WATCHDOG_GRACE_SECS=2 IOS_WATCHDOG_KILL_FILE="$tmp/why" IOS_WATCHDOG_ON_HANG='echo hook-ran' \
  "$wd" bash -c 'echo "** TEST SUCCEEDED **"; sleep 30' 2>&1)"
check "a kill after the final line runs no hook" 0 $?
[[ "$out" != *hook-ran* && "$(cat "$tmp/why")" == final ]] || fail "final-line kill: hook ran or kill file wrong: $out / $(cat "$tmp/why" 2>&1)"
out="$(IOS_WATCHDOG_KILL_FILE="$tmp/none" IOS_WATCHDOG_ON_HANG='echo hook-ran' "$wd" bash -c 'echo fine' 2>&1)"
check "no kill: no hook and no kill file" 0 $?
[[ "$out" != *hook-ran* && ! -e "$tmp/none" ]] || fail "a clean run ran the hook or wrote the kill file: $out"

# xcb (common.sh) raises the build limit to 40 min when the package checkouts are missing. That
# must not reach the test limit: the fake xcodebuild starts its tests and hangs, and has to be
# killed within seconds although the checkouts are missing.
common="$(cd "$(dirname "$0")/.." && pwd)/common.sh"
mkdir -p "$tmp/fake" "$tmp/build"
cat >"$tmp/fake/xcodebuild" <<EOF
#!/usr/bin/env bash
echo "\$IOS_WATCHDOG_SILENCE_MIN/\${IOS_WATCHDOG_TEST_SILENCE_MIN:-}/\${IOS_WATCHDOG_TEST_SILENCE_SECS:-} \$*" >>"$tmp/xcodebuild.calls"
case " \$* " in
  *" -resolvePackageDependencies "*) [[ -e "$tmp/fetch-fails" ]] && { echo "error: no network"; exit 74; }
    mkdir -p "$tmp/build/spm/checkouts"; echo "resolved source packages" ;;
  *) echo "Compiling"; echo "◇ Test run started."; sleep 60 ;;
esac
EOF
chmod +x "$tmp/fake/xcodebuild"
# xcb_run <function and args...>: runs it from common.sh with the fake xcodebuild, no xcbeautify
# on the PATH, and the build directory in $tmp.
xcb_run() {
  PATH="$tmp/fake:/usr/bin:/bin:/usr/sbin:/sbin" bash -c 'source "$1"; BUILD_DIR="$2/build"; SPM_DIR="$BUILD_DIR/spm"
RESOLVED="$2/Package.resolved"; shift 2; "$@"' _ "$common" "$tmp" "$@"
}
: >"$tmp/Package.resolved"
start=$SECONDS
out="$(IOS_WATCHDOG_SILENCE_MIN=8 IOS_WATCHDOG_TEST_SILENCE_SECS=3 xcb_run xcb test 2>&1)"
check "xcb without package checkouts: a hung test is killed on the test limit" 124 $? "with the tests running"
(( SECONDS - start < 20 )) || fail "xcb's test-phase kill took $((SECONDS - start))s"
grep -q '^40//3 ' "$tmp/xcodebuild.calls" || fail "xcb did not keep 40 min for a cold build: $(cat "$tmp/xcodebuild.calls")"

# xcb_fetch_packages (test.sh runs it first): one fetch under the long limit with no test limit,
# then nothing to do, so the build after it runs under the caller's own limits.
: >"$tmp/xcodebuild.calls"
out="$(IOS_WATCHDOG_SILENCE_MIN=8 IOS_WATCHDOG_TEST_SILENCE_MIN=5 xcb_run xcb_fetch_packages 2>&1)"
check "xcb_fetch_packages fetches the missing checkouts" 0 $? "fetching the package checkouts"
grep -q '^40// -resolvePackageDependencies .*-onlyUsePackageVersionsFromResolvedFile' "$tmp/xcodebuild.calls" \
  || fail "the fetch was not a resolve under 40 min with no test limit: $(cat "$tmp/xcodebuild.calls")"
out="$(xcb_run xcb_fetch_packages 2>&1)"
check "xcb_fetch_packages does nothing once the checkouts are there" 0 $?
(( $(wc -l <"$tmp/xcodebuild.calls") == 1 )) || fail "a second fetch ran: $(cat "$tmp/xcodebuild.calls")"
start=$SECONDS
out="$(IOS_WATCHDOG_SILENCE_MIN=8 IOS_WATCHDOG_TEST_SILENCE_SECS=3 xcb_run xcb test 2>&1)"
check "xcb with the checkouts there: still killed on the test limit" 124 $? "with the tests running"
grep -q '^8//3 ' "$tmp/xcodebuild.calls" || fail "xcb raised the build limit with the checkouts there: $(cat "$tmp/xcodebuild.calls")"
rm -rf "$tmp/build/spm"
: >"$tmp/fetch-fails"
out="$(xcb_run xcb_fetch_packages 2>&1)"
check "a failed fetch stops the run and shows xcodebuild's error" 1 $? "error: no network"
[[ "$out" == *"could not fetch the package checkouts"* ]] || fail "a failed fetch does not say what failed: $out"
rm -f "$tmp/fetch-fails" "$tmp/Package.resolved"
: >"$tmp/xcodebuild.calls"
out="$(xcb_run xcb_fetch_packages 2>&1)"
check "xcb_fetch_packages does nothing without pinned packages" 0 $?
[[ ! -s "$tmp/xcodebuild.calls" ]] || fail "a fetch ran with no pinned packages: $(cat "$tmp/xcodebuild.calls")"

(( fails == 0 )) && echo "watchdog: all passed" || { echo "watchdog: $fails failed"; exit 1; }
