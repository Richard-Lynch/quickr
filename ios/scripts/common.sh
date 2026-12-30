# Sourced by the other ios/scripts. Paths, the Xcode guard, simulator lookup and an xcodebuild wrapper.
set -euo pipefail

IOS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ROOT_DIR="$(cd "$IOS_DIR/.." && pwd)"
PROJECT="$IOS_DIR/quickR.xcodeproj"
SCHEME="QuickR"
BUNDLE_ID="com.bahumia.quickr"
# IOS_BUILD_DIR moves it (the script tests build nothing in the real one).
BUILD_DIR="${IOS_BUILD_DIR:-$IOS_DIR/build}"
DERIVED="$BUILD_DIR/dd"
SPM_DIR="$BUILD_DIR/spm"
APP_PATH="$DERIVED/Build/Products/Debug-iphonesimulator/QuickR.app"

# The one tracked lockfile (PLAN §2), present once QuickrKit has remote dependencies. Host
# SwiftPM reads it directly; Xcode 27 also seeds from a local package's lockfile, and gen.sh
# copies it into the generated workspace as well. Both sides run with "only use versions from
# the resolved file", so a stale pin fails the build. `make ios-resolve` updates it.
RESOLVED="$IOS_DIR/QuickrKit/Package.resolved"
WORKSPACE_RESOLVED="$PROJECT/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"

die() { echo "ios: $*" >&2; exit 1; }
warn() { echo "ios: warning: $*" >&2; }

# Full Xcode. The CLT ship an `xcodebuild` stub that errors, so run `-version`.
require_xcodebuild() {
  xcodebuild -version >/dev/null 2>&1 || die "full Xcode not found (xcode-select -p = $(xcode-select -p 2>/dev/null || echo none)).
  Install Xcode 27.x, then: sudo xcode-select -s /Applications/Xcode-27.x.app && sudo xcodebuild -runFirstLaunch"
}

# Full Xcode and xcodegen: the guard every `make ios-*` target runs.
require_xcode() {
  require_xcodebuild
  command -v xcodegen >/dev/null || die "xcodegen not found: brew install xcodegen"
}

# Prints the UDID for a simulator given its exact name or UDID. With several matches
# (same name on different runtimes) the first one, which is the oldest runtime, wins.
sim_udid() {
  local want="$1" udid
  if [[ "$want" == @minimum || "$want" == @current ]]; then
    "$IOS_DIR/scripts/sim-clone.sh" --no-boot "$want"
    return
  fi
  if [[ "$want" =~ ^[0-9A-Fa-f-]{36}$ ]]; then echo "$want"; return; fi
  udid="$(xcrun simctl list devices available | grep -F "    $want (" | head -1 \
    | sed -E 's/.*\(([0-9A-Fa-f-]{36})\).*/\1/')" || true
  [[ -n "$udid" ]] || die "no available simulator named '$want' (see: xcrun simctl list devices available)"
  echo "$udid"
}

# The cap on booted quickR simulators, so parallel worktrees don't swamp the Mac. Every device
# named "quickR ..." counts: the worktree clones (sim-clone.sh names them "<source>
# <dir>-<hash6>") and the shared base devices they come from. Prints one "<udid> <name>" line
# per booted one other than $1, or "self" alone when $1 is already booted (re-booting your own
# device, or using it while booted, never counts against you).
booted_clones() {
  xcrun simctl list -j devices | python3 -c '
import json, sys
me = sys.argv[1]
out = []
for devices in json.load(sys.stdin)["devices"].values():
    for d in devices:
        if d["state"] != "Booted":
            continue
        if d["udid"] == me:
            print("self")
            sys.exit()
        if d["name"].startswith("quickR "):
            out.append(d["udid"] + " " + d["name"])
print("\n".join(out))
' "$1"
}

# The UDID for a make target's simulator $1 (a name or UDID). Used as given when it was set
# explicitly, under CI, or when it is a UDID. When make only defaulted it
# (IOS_SIM_DEFAULTED=1), outside CI, it is this worktree's clone of $1 instead (created if
# missing, not booted), so a plain `make ios-test` never lands on the shared base device.
target_sim_udid() {
  if [[ "${IOS_SIM_DEFAULTED:-0}" == 1 && -z "${CI:-}" && ! "$1" =~ ^[0-9A-Fa-f-]{36}$ ]]; then
    local udid
    udid="$("$IOS_DIR/scripts/sim-clone.sh" --no-boot "$1")" || die "could not find or create this worktree's clone of '$1'"
    echo "ios: using this worktree's simulator $udid (from '$1'; set IOS_SIM/IOS_SIM_MIN for another)" >&2
    echo "$udid"
  else
    sim_udid "$1"
  fi
}

# Boots simulator $1 (if it isn't already) and waits until it is ready, admitted by the cap:
# while IOS_SIM_CAP (default 2; 0 = no cap) other quickR simulators are booted it fails, naming them, or
# with IOS_SIM_WAIT=1 polls every IOS_SIM_WAIT_POLL seconds (default 15) until a slot frees.
# Admission is atomic across worktrees: one machine-wide lock is held from the check until
# the device shows as booted, and released while waiting (then the check runs again).
#
# Waiters are served in order (FIFO): one that has to wait takes a ticket, and a free slot goes
# only to the lowest live ticket, never to whoever polls first. A newcomer finding waiters
# queued joins the queue even when a slot is free. A ticket is the file
# `<number>.<pid>` in SIM_CAP_QUEUE, holding its waiter's start time; it is removed when the
# waiter is admitted or gives up, by an EXIT trap, and, for a waiter that died (its pid gone,
# or reused by another process), by the next waiter that looks. Re-booting a device that is
# already booted, and IOS_SIM_CAP=0, never queue.
SIM_CAP_LOCK="${QUICKR_SIM_CAP_LOCK:-${TMPDIR:-/tmp}/quickr-sim-cap.lockf}"
SIM_CAP_QUEUE="${QUICKR_SIM_CAP_QUEUE:-${SIM_CAP_LOCK%.lockf}.queue}"
_sim_ticket=""
# The caller's handlers for EXIT and the signals, set aside while this process waits.
_sim_saved_traps=""

# A process's start time, which tells it from a later process with the same pid.
_sim_started() { ps -o lstart= -p "$1" 2>/dev/null | tr -s ' '; }

# Under the lock: removes dead waiters' tickets, then prints the live ones, lowest first.
_sim_live_tickets() {
  local file pid
  mkdir -p "$SIM_CAP_QUEUE"
  for file in "$SIM_CAP_QUEUE"/[0-9]*.[0-9]*; do
    [[ -e "$file" ]] || continue
    pid="${file##*.}"
    if [[ "$(_sim_started "$pid")" == "$(cat "$file" 2>/dev/null)" && -n "$(_sim_started "$pid")" ]]; then
      echo "$file"
    else
      rm -f "$file"
    fi
  done | sort
}

# Under the lock: this process's ticket, taken from the counter if it has none. The waiter is
# the process running this, which in a subshell isn't `$$` (bash 3.2 has no BASHPID): a child
# `sh` started as a plain command reports it as its parent.
_sim_take_ticket() {
  [[ -n "$_sim_ticket" && -e "$_sim_ticket" ]] && return 0
  local next pid
  next="$(cat "$SIM_CAP_QUEUE/next" 2>/dev/null || echo 0)"
  [[ "$next" =~ ^[0-9]+$ ]] || next=0
  echo $((next + 1)) >"$SIM_CAP_QUEUE/next"
  sh -c 'echo $PPID' >"$SIM_CAP_QUEUE/pid.$next"
  read -r pid <"$SIM_CAP_QUEUE/pid.$next"
  rm -f "$SIM_CAP_QUEUE/pid.$next"
  _sim_ticket="$SIM_CAP_QUEUE/$(printf '%012d' "$next").$pid"
  _sim_started "$pid" >"$_sim_ticket"
}

# While waiting: the ticket is dropped however the process ends. EXIT drops it, then runs the
# caller's own EXIT handler with `$?` as it was and errexit as it was; INT, TERM and HUP (fatal
# by default, and then no EXIT trap would run) end the process through EXIT, unless the caller
# traps them itself (an ignored signal, `trap '' TERM`, stays ignored). The caller's traps are
# saved as they were, present or absent, and put back when admitted.
_sim_trap_ticket() {
  local words sig handler present
  _sim_saved_traps=""
  for sig in EXIT INT TERM HUP; do
    words=()
    eval "words=($(trap -p "$sig"))"
    present=0; handler=""
    if (( ${#words[@]} > 0 )); then present=1; handler="${words[2]}"; fi
    _sim_saved_traps+="$(printf '%s %s %q' "$sig" "$present" "$handler")"$'\n'
    case "$sig" in
      EXIT)
        # The handler runs at the end of an `||` list, after a command that returns the saved
        # status: `$?` is that status inside it, and errexit (if the caller set it) still applies.
        # (An empty handler, `trap '' EXIT`, has nothing to run, and would leave empty bodies.)
        if (( present )) && [[ -n "$handler" ]]; then
          trap "_sim_rc=\$?; _sim_drop_ticket; if (( _sim_rc == 0 )); then $handler
else _sim_status \$_sim_rc || { $handler
}; fi" EXIT
        else
          trap '_sim_drop_ticket' EXIT
        fi
        ;;
      INT) (( present )) || trap 'exit 130' INT ;;
      TERM) (( present )) || trap 'exit 143' TERM ;;
      HUP) (( present )) || trap 'exit 129' HUP ;;
    esac
  done
}

_sim_status() { return "$1"; }

# Admitted: the caller's traps back exactly as they were (absent, ignored or a handler).
_sim_untrap_ticket() {
  local sig present handler
  while read -r sig present handler; do
    [[ -n "$sig" ]] || continue
    eval "handler=$handler"
    if (( present )); then trap -- "$handler" "$sig"; else trap - "$sig"; fi
  done <<<"$_sim_saved_traps"
  _sim_saved_traps=""
}

_sim_drop_ticket() {
  [[ -n "$_sim_ticket" ]] && rm -f "$_sim_ticket"
  _sim_ticket=""
}

# Resource guards for a new boot (sim_boot, before admission):
# - disk: refuses while the volume holding the simulators has under IOS_SIM_MIN_FREE_GB
#   (default 15) free, suggesting `make ios-prune`: a full disk fails boots and builds midway;
# - memory: while `memory_pressure` reports under IOS_SIM_MIN_FREE_PCT (default 20) % of memory
#   free, waits (polling every IOS_SIM_MEM_POLL s, default 15) up to IOS_SIM_MEM_WAIT s
#   (default 600), saying why, then refuses: another simulator under pressure stalls them all.
# Both are checked before admission and again when the boot is admitted (a wait for a slot can
# be long), without holding the cap lock while waiting.
# An unreadable figure doesn't block. IOS_SIM_RESOURCE_GUARD=0 turns both off.
_sim_free_gb() {
  local dir="${IOS_SIM_DATA_DIR:-$HOME/Library/Developer/CoreSimulator}"
  [[ -d "$dir" ]] || dir="$HOME"
  df -k "$dir" 2>/dev/null | awk 'NR == 2 && $4 ~ /^[0-9]+$/ { print int($4 / 1048576) }'
}
_sim_free_mem_pct() {
  memory_pressure -Q 2>/dev/null | sed -nE 's/.*memory free percentage: *([0-9]+)%.*/\1/p' | head -1
}
# Non-blocking: 0 when both are fine, 1 for the disk, 2 for memory.
_sim_resources_now() {
  [[ "${IOS_SIM_RESOURCE_GUARD:-1}" == 0 ]] && return 0
  local gb pct
  gb="$(_sim_free_gb)"
  [[ -n "$gb" ]] && (( gb < ${IOS_SIM_MIN_FREE_GB:-15} )) && return 1
  pct="$(_sim_free_mem_pct)"
  [[ -n "$pct" ]] && (( pct < ${IOS_SIM_MIN_FREE_PCT:-20} )) && return 2
  return 0
}
# The memory wait's start, so waits before and during admission share one bound.
_sim_mem_wait_start=""
_sim_resources_ok() {
  [[ "${IOS_SIM_RESOURCE_GUARD:-1}" == 0 ]] && return 0
  local min_gb="${IOS_SIM_MIN_FREE_GB:-15}" min_pct="${IOS_SIM_MIN_FREE_PCT:-20}"
  local limit="${IOS_SIM_MEM_WAIT:-600}" poll="${IOS_SIM_MEM_POLL:-15}" gb pct said=0
  gb="$(_sim_free_gb)"
  if [[ -n "$gb" ]] && (( gb < min_gb )); then
    die "only ${gb} GB free on the simulators' disk (under IOS_SIM_MIN_FREE_GB=$min_gb): not booting another simulator. Free space first: make ios-prune (IOS_PRUNE_DRY_RUN=1 to see what it would remove)"
  fi
  while pct="$(_sim_free_mem_pct)"; [[ -n "$pct" ]] && (( pct < min_pct )); do
    [[ -n "$_sim_mem_wait_start" ]] || _sim_mem_wait_start=$SECONDS
    if (( SECONDS - _sim_mem_wait_start >= limit )); then
      die "memory still under pressure after ${limit}s (${pct}% free, under IOS_SIM_MIN_FREE_PCT=$min_pct): not booting another simulator. Shut one down, or quit something big"
    fi
    if (( !said )); then
      echo "ios: waiting for memory: ${pct}% free, under IOS_SIM_MIN_FREE_PCT=$min_pct (up to ${limit}s; another simulator under pressure stalls them all)" >&2
      said=1
    fi
    sleep "$poll"
  done
  return 0
}

# Settings ▸ General ▸ AutoFill & Passwords ▸ AutoFill Passwords and Passkeys, off, on a booted
# test simulator (it persists in the device). The app labels the service-token fields for Password
# AutoFill (DEVICE-DAY §6), so with it on iOS offers "Save Password?" seconds after a UI test types
# a token, over whatever the test taps next (#60, #89). Off, iOS never offers. The app is
# unchanged; AutoFill itself is a device check. test.sh runs it for UI plans and sim-clone.sh for
# the worktree's clone (a test device), never sim_boot: sim-run.sh, shots and demos on another
# simulator keep the user's setting.
sim_autofill_off() {
  xcrun simctl spawn "$1" defaults write com.apple.WebUI AutoFillPasswords -bool NO >/dev/null 2>&1
}

sim_boot() {
  local udid="$1" cap="${IOS_SIM_CAP:-2}" booted count announced=0 lock_status tickets ahead position
  local last_position=0 trapped=0
  # CI runs one simulator per runner: no cap to enforce, and xcodebuild boots the device itself
  # (an unbounded `simctl bootstatus -b` there stalled a run until the step's time limit).
  [[ -n "${CI:-}" ]] && return 0
  # Booting another simulator needs room: refuse on a nearly full disk, wait out memory pressure.
  [[ "$(booted_clones "$udid")" == self ]] || _sim_resources_ok
  while :; do
    exec 8>>"$SIM_CAP_LOCK"
    lock_status=0
    /usr/bin/lockf -t "${IOS_SIM_LOCK_WAIT:-900}" 8 >/dev/null 2>&1 || lock_status=$?
    (( lock_status == 0 )) || { exec 8>&-; _sim_drop_ticket; die "could not take the simulator lock $SIM_CAP_LOCK (lockf $lock_status)"; }
    booted="$(booted_clones "$udid")"
    count="$(grep -c . <<<"$booted" || true)"
    tickets="$(_sim_live_tickets)"
    # Live tickets ahead of this process's own (all of them if it has none yet).
    if [[ -n "$_sim_ticket" ]]; then
      ahead="$(grep -c . <<<"$(awk -v me="$_sim_ticket" '$0 < me' <<<"$tickets")" || true)"
    else
      ahead="$(grep -c . <<<"$tickets" || true)"
    fi
    if [[ "$booted" == self || "$cap" == 0 ]] || { (( count < cap )) && (( ahead == 0 )); }; then
      # The disk and memory again, now that it is its turn (a wait for a slot can be long). Under
      # pressure: let go of the lock, wait (the same bound), and take its turn again.
      if [[ "$booted" != self ]] && ! _sim_resources_now; then
        exec 8>&-
        _sim_resources_ok
        continue
      fi
      _sim_drop_ticket
      # A held device this admission boots is marked as booted by a hold, under the same lock
      # as the decision, so the run's release shuts it down (and only then: one it found booted
      # is someone else's).
      if [[ "$booted" != self && "$_sim_held" == "$udid" ]]; then
        mkdir -p "$SIM_HOLDS/$udid"
        : >"$SIM_HOLDS/$udid/ours"
      fi
      # The boot runs without fd 8, so nothing it starts can hold the lock.
      # Bounded: a boot that never completes fails here instead of stalling the caller.
      if ! perl -e 'alarm shift; exec @ARGV' "${IOS_SIM_BOOT_TIMEOUT:-300}" \
        xcrun simctl bootstatus "$udid" -b >/dev/null 8>&-; then
        exec 8>&-
        die "simulator $udid did not finish booting within ${IOS_SIM_BOOT_TIMEOUT:-300} s"
      fi
      exec 8>&-
      (( trapped )) && _sim_untrap_ticket
      return 0
    fi
    if [[ "${IOS_SIM_WAIT:-0}" != 1 ]]; then
      exec 8>&-
      if (( count < cap )); then
        die "$ahead waiting ahead for a simulator slot (IOS_SIM_CAP=$cap); wait your turn (--wait / IOS_SIM_WAIT=1)"
      fi
      die "$count quickR simulators are booted (IOS_SIM_CAP=$cap); shut one down or wait (--wait / IOS_SIM_WAIT=1):
$(sed 's/^/  /' <<<"$booted")"
    fi
    if [[ -z "$_sim_ticket" ]]; then
      # Traps first: a signal between taking the ticket and trapping would leave it behind.
      _sim_trap_ticket
      trapped=1
      _sim_take_ticket
    fi
    exec 8>&-
    position=$(( ahead + 1 ))
    if (( !announced )); then
      echo "ios: waiting for a simulator slot ($count booted, IOS_SIM_CAP=$cap; place $position in the queue):" >&2
      sed 's/^/  /' <<<"$booted" >&2
      announced=1
      last_position=$position
    elif (( position != last_position )); then
      echo "ios: still waiting for a simulator slot: place $position in the queue" >&2
      last_position=$position
    fi
    sleep "${IOS_SIM_WAIT_POLL:-15}"
  done
}

# Simulator holds: an automated run (test.sh, check-ios.sh, perf-cold-start.sh, spike-proof.sh,
# demo-record.sh, shots.sh) never leaves a simulator booted that it booted, so a finished or
# failed run doesn't keep a cap slot. `sim_hold <udid>` registers the run as a holder of the
# device, then boots it through the cap (sim_boot); `sim_release`, also run by the EXIT trap it
# installs (INT, TERM and HUP end the run through EXIT), shuts the device down when a hold booted
# it and no other live run still holds it. A device already booted with no hold on it (an
# interactive session: sim-run.sh, sim-clone.sh, Xcode) is left booted, and so is any device
# when IOS_SIM_KEEP=1 (it also stops later holders shutting it down). Under CI sim_boot boots
# nothing (xcodebuild boots the runner's one simulator, and the runner is discarded), so there
# is nothing of the run's to shut down: sim_hold is sim_boot.
#
# A hold is the file <SIM_HOLDS>/<udid>/<pid> with the holder's start time (like the cap's
# tickets: a dead holder's file is pruned), and <udid>/ours marks a device a hold's admission
# booted (set by sim_boot under the cap lock, removed once the device is shut down).
# Registering and the last release's check-and-shutdown run under the cap lock, so no run joins
# a device while it is being shut down. Callers set their own EXIT trap before sim_hold (it
# runs theirs after releasing), or call sim_release in it.
SIM_HOLDS="${QUICKR_SIM_HOLDS:-${SIM_CAP_LOCK%.lockf}.holds}"
# <SIM_OWNERS>/<udid>: the worktree a clone belongs to, written by sim-clone.sh (prune.sh).
SIM_OWNERS="${QUICKR_SIM_OWNERS:-${SIM_CAP_LOCK%.lockf}.owners}"
_sim_held=""
_sim_holder=""

# Under the lock: the live holds of device directory $1 (dead ones removed).
_sim_live_holds() {
  local file pid
  for file in "$1"/[0-9]*; do
    [[ -e "$file" ]] || continue
    pid="${file##*/}"
    if [[ -n "$(_sim_started "$pid")" && "$(_sim_started "$pid")" == "$(cat "$file" 2>/dev/null)" ]]; then
      echo "$file"
    else
      rm -f "$file"
    fi
  done
}

# Whether simctl confirms device $1 isn't booted: a failed query (CoreSimulator down, a
# device it doesn't list) confirms nothing.
_sim_confirmed_down() {
  local state
  state="$(xcrun simctl list -j devices 2>/dev/null | python3 -c '
import json, sys
for devices in json.load(sys.stdin)["devices"].values():
    for d in devices:
        if d["udid"] == sys.argv[1]:
            print(d["state"])
' "$1" 2>/dev/null)" || return 1
  [[ -n "$state" && "$state" != Booted && "$state" != Booting && "$state" != "Shutting Down" ]]
}

# The cap lock on fd 7 (sim_boot uses fd 8: never call it with this held).
_sim_hold_lock() {
  exec 7>>"$SIM_CAP_LOCK"
  /usr/bin/lockf -t "${IOS_SIM_LOCK_WAIT:-900}" 7 >/dev/null 2>&1 && return 0
  exec 7>&-
  return 1
}

sim_hold() {
  local udid="$1" dir pid
  [[ -n "${CI:-}" ]] && { sim_boot "$udid"; return; }
  [[ -z "$_sim_held" ]] || die "sim_hold: already holding $_sim_held (sim_release it first)"
  dir="$SIM_HOLDS/$udid"
  _sim_trap_hold
  _sim_hold_lock || die "could not take the simulator lock $SIM_CAP_LOCK to hold $udid"
  mkdir -p "$dir"
  # The holder is the process running this (in a subshell that isn't `$$`; see _sim_take_ticket):
  # a child `sh` reports it as its parent. Through a file: in `$(...)` the parent would be the
  # substitution's own subshell, gone by the time it is read.
  sh -c 'echo $PPID' >"$dir/pid.$$"
  read -r pid <"$dir/pid.$$"
  rm -f "$dir/pid.$$"
  _sim_holder="$dir/$pid"
  _sim_started "$pid" >"$_sim_holder"
  _sim_held="$udid"
  exec 7>&-
  # sim_boot marks the device `ours` if its admission boots it. A device found booted keeps
  # whatever mark it has: a hold booted it (perhaps one that died), or someone's session did.
  sim_boot "$udid"
}

sim_release() {
  [[ -n "$_sim_held" ]] || return 0
  local udid="$_sim_held" dir="$SIM_HOLDS/$_sim_held"
  _sim_held=""
  # Interrupted inside sim_boot's admission, this process still holds the cap lock on fd 8:
  # let go of it first, or taking it again on fd 7 below would wait on itself.
  exec 8>&-
  if ! _sim_hold_lock; then
    rm -f "$_sim_holder"
    warn "could not take the simulator lock to release $udid; it may stay booted"
    return 0
  fi
  rm -f "$_sim_holder"
  if [[ "${IOS_SIM_KEEP:-0}" == 1 ]]; then
    rm -f "$dir/ours"
    echo "ios: keeping $udid booted (IOS_SIM_KEEP=1)" >&2
  elif [[ -e "$dir/ours" && -z "$(_sim_live_holds "$dir")" ]]; then
    echo "ios: shutting down $udid (booted for this run)" >&2
    # The mark goes only once it is down: a failed shutdown leaves it for the next hold to retry.
    if perl -e 'alarm shift; exec @ARGV' "${IOS_SIM_SHUTDOWN_TIMEOUT:-120}" xcrun simctl shutdown "$udid" \
      >/dev/null 2>&1 || _sim_confirmed_down "$udid"; then
      rm -f "$dir/ours"
    else
      warn "could not shut down $udid; the next run that holds it will try again"
    fi
  fi
  exec 7>&-
  return 0
}

# Starts booting simulator $1 in the background and returns at once, so the boot overlaps the
# build instead of following it; xcodebuild still waits for the device itself, so a boot that
# fails or is slow here costs nothing. For CI, where sim_hold does not boot (see sim_boot).
# Prints how long the boot took, or that it did not finish within IOS_SIM_BOOT_TIMEOUT seconds
# (default 300). sim_preboot_stop ends the wait if it is still going.
# With IOS_PHASE_MARKS set (test.sh), the boot's end is marked there for the phase table.
_sim_preboot_pid=""
sim_preboot() {
  local udid="$1" limit="${IOS_SIM_BOOT_TIMEOUT:-300}"
  (
    started=$SECONDS
    if perl -e 'alarm shift; exec @ARGV' "$limit" xcrun simctl bootstatus "$udid" -b >/dev/null 2>&1; then
      echo "ios: simulator $udid finished booting in the background after $((SECONDS - started))s" >&2
      [[ -z "${IOS_PHASE_MARKS:-}" ]] || echo "$(date +%s) simulator-booted" >>"$IOS_PHASE_MARKS"
    else
      echo "ios: simulator $udid did not finish booting in the background within ${limit}s; xcodebuild waits for it itself" >&2
    fi
  ) </dev/null >&2 &
  _sim_preboot_pid=$!
  echo "ios: booting simulator $udid in the background while the build runs" >&2
}

# The same boot, waited for (IOS_SIM_PREBOOT=wait): xcodebuild then starts on a booted device,
# and the boot's time is a number of its own. A boot that does not finish is only reported.
sim_preboot_wait() {
  sim_preboot "$1"
  wait "$_sim_preboot_pid" 2>/dev/null || true
  _sim_preboot_pid=""
}

sim_preboot_stop() {
  [[ -n "$_sim_preboot_pid" ]] || return 0
  pkill -P "$_sim_preboot_pid" 2>/dev/null || true
  kill "$_sim_preboot_pid" 2>/dev/null || true
  wait "$_sim_preboot_pid" 2>/dev/null || true
  _sim_preboot_pid=""
}

# CI diagnostics (IOS_CI_DIAG=1, https://github.com/Richard-Lynch/quickr/issues/429): what the
# runner is, once, and how loaded it is, every IOS_CI_DIAG_SECS seconds (default 30) until
# diag_stop, one "ios-diag:" line each: load, free memory, pages swapped out, and the five
# busiest processes. Each probe is bounded, so a starved Mac shows as late or missing lines.
_diag_pid=""
diag_host() {
  echo "ios-diag: host: $(sysctl -n hw.ncpu 2>/dev/null) CPUs, $(( $(sysctl -n hw.memsize 2>/dev/null || echo 0) / 1073741824 )) GB memory, $(sw_vers -productVersion 2>/dev/null), free disk $(df -h / | awk 'NR == 2 { print $4 }')" >&2
  { echo "ios-diag: simulator runtimes:"; xcrun simctl list runtimes; echo "ios-diag: simulator devices:"; xcrun simctl list devices; } 2>&1 \
    | grep -v '^$' | sed 's/^/ios-diag:   /' >&2 || true
  echo "ios-diag: Spotlight: $(mdutil -s / 2>&1 | tr '\n' ' ')" >&2
}
diag_line() {
  # Every reading is bounded and may fail: on a starved machine a slow one must not end the loop.
  local limit='alarm 10; exec @ARGV' free swap busy load
  free="$(perl -e "$limit" sysctl -n kern.memorystatus_level 2>/dev/null || true)"
  swap="$(perl -e "$limit" sysctl -n vm.swapusage 2>/dev/null | awk '{ print $6 }' || true)"
  busy="$(perl -e "$limit" ps -Aro %cpu,rss,comm 2>/dev/null | awk 'NR > 1 && NR <= 9 { n = split($3, p, "/"); printf "%s%s %s%% %dMB; ", p[n], ($3 ~ /CoreSimulator|RuntimeRoot/ ? "(sim)" : ""), $1, $2 / 1024 }' || true)"
  load="$(perl -e "$limit" sysctl -n vm.loadavg 2>/dev/null | tr -d '{}' | awk '{ print $1 }' || true)"
  echo "ios-diag: $(date -u +%H:%M:%S) load ${load:-?}, memory free ${free:-?}%, swap used ${swap:-?}, busiest: ${busy:-?}" >&2
}
diag_start() {
  # The sleep is waited for, so the TERM from diag_stop ends the loop at once.
  ( trap 'exit 0' TERM; while :; do diag_line; sleep "${IOS_CI_DIAG_SECS:-30}" & wait $!; done ) </dev/null >&2 &
  _diag_pid=$!
}
diag_stop() {
  [[ -n "$_diag_pid" ]] || return 0
  kill "$_diag_pid" 2>/dev/null || true
  wait "$_diag_pid" 2>/dev/null || true
  _diag_pid=""
}

# sim_hold's traps: EXIT releases, then runs the caller's own EXIT handler with `$?` and errexit
# as they were (as _sim_trap_ticket does); INT, TERM and HUP end the run through EXIT unless the
# caller traps them itself.
_sim_trap_hold() {
  local words sig handler present
  for sig in EXIT INT TERM HUP; do
    words=()
    eval "words=($(trap -p "$sig"))"
    present=0; handler=""
    if (( ${#words[@]} > 0 )); then present=1; handler="${words[2]}"; fi
    case "$sig" in
      EXIT)
        if (( present )) && [[ -n "$handler" ]]; then
          trap "_sim_rc=\$?; sim_release; if (( _sim_rc == 0 )); then $handler
else _sim_status \$_sim_rc || { $handler
}; fi" EXIT
        else
          trap 'sim_release' EXIT
        fi
        ;;
      INT) (( present )) || trap 'exit 130' INT ;;
      TERM) (( present )) || trap 'exit 143' TERM ;;
      HUP) (( present )) || trap 'exit 129' HUP ;;
    esac
  done
}

# Parallel compile jobs per build. Several worktrees build at once on one Mac, and each
# build defaults to one job per core, which oversubscribes it badly. IOS_JOBS=0 = no cap.
IOS_JOBS="${IOS_JOBS:-4}"

# Runs a command with a wall-clock limit (widget-proof.sh, spike-proof.sh): run_limited <seconds>
# <command> [args...]. The command runs in a process group of its own, which is stopped as a
# whole (TERM, then KILL after IOS_LIMIT_GRACE_SECS) past the limit, on INT or TERM, and when
# the command exits with anything of it left running. Returns the command's status, or 124 when
# the limit stopped it. See limit.pl. (`pkill -P` on test.sh reached only its children:
# xcodebuild, further down the watchdog pipeline, kept running.)
run_limited() {
  perl "$IOS_DIR/scripts/limit.pl" "$@"
}

# Runs a command under watchdog.sh: killed, with its whole process group, after
# IOS_WATCHDOG_SILENCE_MIN minutes without any output (default 20), or 60 s after xcodebuild's
# final "** … SUCCEEDED/FAILED **" line if it hasn't exited by then. IOS_WATCHDOG=0 turns it
# off. Output is merged onto stdout.
watchdog() {
  "$IOS_DIR/scripts/watchdog.sh" "$@"
}

# xcodebuild against the generated project, with shared DerivedData and SPM checkout dirs.
# XCODEBUILD runs instead of xcodebuild when set (testflight.sh filters the output first).
# Packages resolve only to the tracked pins when there are any. Runs under the watchdog;
# output goes through xcbeautify when it is installed. xcbeautify block-buffers a pipe (a CI
# log saw nothing until it exited), so it writes to a terminal of its own (linebuffered.py)
# and its lines stream.
xcb() {
  local args=(-project "$PROJECT" -scheme "$SCHEME" -derivedDataPath "$DERIVED"
    -clonedSourcePackagesDirPath "$SPM_DIR")
  [[ -f "$RESOLVED" ]] && args+=(-onlyUsePackageVersionsFromResolvedFile)
  [[ "$IOS_JOBS" != 0 ]] && args+=(-jobs "$IOS_JOBS")
  args+=("$@")
  # The first build fetches the packages, which can be quiet for a long time: at least 40 min
  # then, even when IOS_WATCHDOG_SILENCE_MIN is lower (CI sets 8 for the test step). Only that
  # limit is raised: IOS_WATCHDOG_TEST_SILENCE_MIN, which holds once the tests are running, stays
  # as set, so a hung test is still killed on time after a cold fetch. test.sh fetches first
  # (xcb_fetch_packages), so there the lower limit holds for its build too.
  local silence="${IOS_WATCHDOG_SILENCE_MIN:-20}"
  [[ -d "$SPM_DIR/checkouts" ]] || (( silence >= 40 )) || silence=40
  if command -v xcbeautify >/dev/null; then
    IOS_WATCHDOG_SILENCE_MIN="$silence" watchdog "${XCODEBUILD:-xcodebuild}" "${args[@]}" | "$IOS_DIR/scripts/linebuffered.py" xcbeautify --quiet
  else
    IOS_WATCHDOG_SILENCE_MIN="$silence" watchdog "${XCODEBUILD:-xcodebuild}" "${args[@]}"
  fi
}

# Fetches the package checkouts when there are none yet (a fresh clone, CI without its cache),
# in an xcodebuild call of its own with the long silence limit a fetch needs, so the build and
# test call after it runs under the caller's own limits. Does nothing once they are there, or
# when no remote package is pinned. Its output goes to build/fetch-packages.log, shown if it fails.
xcb_fetch_packages() {
  [[ -f "$RESOLVED" && ! -d "$SPM_DIR/checkouts" ]] || return 0
  local args=(-resolvePackageDependencies -project "$PROJECT" -scheme "$SCHEME" -clonedSourcePackagesDirPath "$SPM_DIR"
    -onlyUsePackageVersionsFromResolvedFile)
  local silence="${IOS_WATCHDOG_SILENCE_MIN:-20}" log="$BUILD_DIR/fetch-packages.log"
  (( silence >= 40 )) || silence=40
  mkdir -p "$BUILD_DIR"
  echo "ios: fetching the package checkouts into $SPM_DIR" >&2
  # No test runs here, so no test-phase limit.
  if ! IOS_WATCHDOG_SILENCE_MIN="$silence" IOS_WATCHDOG_TEST_SILENCE_MIN="" IOS_WATCHDOG_TEST_SILENCE_SECS="" \
    watchdog xcodebuild "${args[@]}" >"$log"; then
    tail -n 40 "$log" >&2
    die "could not fetch the package checkouts (xcodebuild -resolvePackageDependencies; all of it: $log)"
  fi
}

# `swift test` for QuickrKit on the host, held to the tracked pins when there are any.
swift_test() {
  local flags=()
  [[ -f "$RESOLVED" ]] && flags+=(--only-use-versions-from-resolved-file)
  [[ "$IOS_JOBS" != 0 ]] && flags+=(--jobs "$IOS_JOBS")
  watchdog swift test --package-path "$IOS_DIR/QuickrKit" ${flags[@]+"${flags[@]}"} "$@"
}
