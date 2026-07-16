#!/usr/bin/env bash
# Pins the secondmate tasking deadline (fm_secondmate_tasking_stalled).
#
# The incident this guards: 2026-07-15 a tasked secondmate sat in opencode PLAN
# MODE all night - briefs landed, the pane showed "esc interrupt" (BUSY), it
# could not write a file, and it produced nothing. The stale backbone exempts a
# secondmate (idle is healthy by charter) AND would have scored that pane busy
# anyway, so nothing woke firstmate and the captain was the only detector.
#
# The contract: hold a secondmate to the WORK, never to the send or the pane.
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO=$(cd "$SCRIPT_DIR/.." && pwd)
# shellcheck source=bin/fm-classify-lib.sh
. "$REPO/bin/fm-classify-lib.sh"

PASS=0; FAIL=0
ok()   { PASS=$((PASS+1)); printf 'ok   - %s\n' "$1"; }
bad()  { FAIL=$((FAIL+1)); printf 'FAIL - %s\n' "$1"; }
check(){ if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (want=$3 got=$2)"; fi; }

TMP=$(mktemp -d); trap 'rm -rf "$TMP"' EXIT
STATE="$TMP/state"; HOME_DIR="$TMP/home"
mkdir -p "$STATE" "$HOME_DIR/state"

verdict() { if fm_secondmate_tasking_stalled "$@"; then echo stalled; else echo healthy; fi; }

# --- 1. never tasked: an idle secondmate with an empty queue is HEALTHY -------
# This is the charter, and the reason the blanket exemption existed at all.
check "never tasked -> healthy" "$(verdict sm "$STATE" "$HOME_DIR")" healthy

# --- 2. tasked, silent, past grace: STALLED (the night that was lost) ---------
echo $(( $(date +%s) - 5000 )) > "$STATE/sm.tasked"
export FM_SECONDMATE_TASK_GRACE=900
check "tasked + silent past grace -> stalled" "$(verdict sm "$STATE" "$HOME_DIR")" stalled

# --- 3. tasked but still inside grace: HEALTHY (no trigger-happy wake) --------
echo $(( $(date +%s) - 60 )) > "$STATE/sm.tasked"
check "tasked inside grace -> healthy" "$(verdict sm "$STATE" "$HOME_DIR")" healthy

# --- 4. it REPORTED after being tasked: HEALTHY ------------------------------
echo $(( $(date +%s) - 5000 )) > "$STATE/sm.tasked"
sleep 1; : > "$STATE/sm.status"   # status newer than the tasking marker
check "responded via status -> healthy" "$(verdict sm "$STATE" "$HOME_DIR")" healthy

# --- 5. a STALE status (older than the tasking) does NOT clear it -------------
# The exact shape of the incident: its last line was a leftover "done:" from the
# PREVIOUS job, so any last-line check would read "at rest" and stay silent.
rm -f "$STATE/sm.status"
: > "$STATE/sm.status"
printf 'done: merged PR #7\n' > "$STATE/sm.status"
sleep 1; echo $(( $(date +%s) - 5000 )) > "$STATE/sm.tasked"   # tasked AFTER that report
check "stale prior report -> still stalled" "$(verdict sm "$STATE" "$HOME_DIR")" stalled

# --- 6. it DELEGATED after being tasked: HEALTHY -----------------------------
# Idling while its own crewmate works is correct behavior, not a stall.
sleep 1; : > "$HOME_DIR/state/child-task.meta"
check "delegated in own home -> healthy" "$(verdict sm "$STATE" "$HOME_DIR")" healthy

# --- 7. a crewmate meta OLDER than the tasking does not clear it -------------
rm -f "$HOME_DIR"/state/*.meta
: > "$HOME_DIR/state/old-task.meta"
sleep 1; echo $(( $(date +%s) - 5000 )) > "$STATE/sm.tasked"
check "pre-existing child meta -> still stalled" "$(verdict sm "$STATE" "$HOME_DIR")" stalled

# --- 8. a corrupt marker must never wedge the watcher ------------------------
printf 'not-an-epoch\n' > "$STATE/sm.tasked"
check "corrupt marker -> healthy (fail-open, never crash)" "$(verdict sm "$STATE" "$HOME_DIR")" healthy

printf '\n%s passed, %s failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
