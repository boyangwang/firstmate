#!/usr/bin/env bash
# Pins the secondmate PROGRESS deadline (fm_secondmate_progress_stalled).
#
# The hole this closes, found 2026-07-16: the tasking deadline
# (fm_secondmate_tasking_stalled) covers only the START of work - the
# secondmate's FIRST evidence of acting discharges it permanently - and the
# stale backbone exempts kind=secondmate outright, because an idle secondmate IS
# healthy by charter. So a secondmate that starts, spawns crewmates, writes one
# status line, and THEN wedges is invisible to BOTH layers. That is the
# lost-night failure surviving one layer up: the entry got patched, the middle
# did not.
#
# The contract, same philosophy as the tasking deadline: hold a secondmate to
# the WORK, never to the pane (the pane lies - opencode prints "esc interrupt"
# in plan mode, where it cannot write). Progress = something in its OWN home
# moved. Watcher internals are deliberately NOT progress: they tick whether or
# not any work happens, so counting them would let a wedge look alive forever.
#
# Scope discipline: this ADDS coverage for a WORKING secondmate. It must never
# alarm on an idle one - that exemption is correct and stays.
set -uo pipefail

SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
REPO=$(cd "$SCRIPT_DIR/.." && pwd)
# shellcheck source=bin/fm-classify-lib.sh
. "$REPO/bin/fm-classify-lib.sh"

PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf 'ok   - %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf 'FAIL - %s\n' "$1"; }
ck()  { if [ "$2" = "$3" ]; then ok "$1"; else bad "$1 (got $2, want $3)"; fi; }

T=$(mktemp -d)
trap 'rm -rf "$T"' EXIT
STATE="$T/state"; HOME_D="$T/home"
mkdir -p "$STATE" "$HOME_D/state"

run() { fm_secondmate_progress_stalled sm "$STATE" "$HOME_D" && echo stalled || echo healthy; }

# An idle secondmate is a RESTING secondmate. The charter exemption must survive
# this check entirely, at any age - otherwise we have re-litigated the exemption
# instead of completing it.
ck "idle secondmate with no work never alarms" "$(FM_SECONDMATE_PROGRESS_GRACE=1 run)" healthy

: > "$HOME_D/state/t1.meta"
ck "work in flight and moving is healthy" "$(FM_SECONDMATE_PROGRESS_GRACE=1800 run)" healthy

# The actual hole: work in flight, nothing has moved.
touch -t 202601010000 "$HOME_D/state/t1.meta"
ck "work in flight but nothing moved -> stalled" "$(FM_SECONDMATE_PROGRESS_GRACE=1800 run)" stalled

# A crewmate turn-end is the frequent real progress signal.
: > "$HOME_D/state/t1.turn-ended"
ck "a fresh crewmate turn-end clears the stall" "$(FM_SECONDMATE_PROGRESS_GRACE=1800 run)" healthy

touch -t 202601010000 "$HOME_D/state/t1.turn-ended"
: > "$HOME_D/state/t1.status"
ck "a fresh crewmate status write clears the stall" "$(FM_SECONDMATE_PROGRESS_GRACE=1800 run)" healthy

# The one that matters most: a ticking watcher beacon proves the watcher is
# alive, never that work is moving. If internals counted, a wedged secondmate
# would look healthy forever - the exact failure mode being closed.
touch -t 202601010000 "$HOME_D/state/t1.status"
: > "$HOME_D/state/.last-watcher-beat"
: > "$HOME_D/state/.heartbeat-streak"
ck "a ticking watcher beacon does NOT mask a wedge" "$(FM_SECONDMATE_PROGRESS_GRACE=1800 run)" stalled

# Fail-open: never invent an alarm from a home we cannot read.
ck "unreadable home does not invent an alarm" \
   "$(fm_secondmate_progress_stalled sm "$STATE" "" && echo stalled || echo healthy)" healthy
ck "nonexistent home does not invent an alarm" \
   "$(fm_secondmate_progress_stalled sm "$STATE" "$T/nope" && echo stalled || echo healthy)" healthy

# --- busy-child exemption (fm_secondmate_progress_alarm) ---------------------
# The alarm layers a child-activity check over the pure stall: a child crewmate
# mid-run or mid-generation IS progress even when the secondmate wrote no status,
# so a stalled-but-working secondmate must NOT alarm. This false positive fired
# 3x in one session on a healthy secondmate; the exemption is the fix.
#
# Set the state back to STALLED (the meta is old from the beacon case above).
touch -t 202601010000 "$HOME_D/state/t1.meta" "$HOME_D/state/t1.status" "$HOME_D/state/t1.turn-ended"

alarm() { fm_secondmate_progress_alarm sm "$STATE" "$HOME_D" && echo alarm || echo quiet; }

# Probe stubs injected in place of the watcher's real busy-child probe.
child_busy()  { return 0; }   # a child IS working
child_idle()  { return 1; }   # no child working

# Baseline: stalled and no active child -> alarm.
ck "stalled with no busy child alarms" \
   "$(FM_SECONDMATE_PROGRESS_GRACE=1800 FM_SECONDMATE_CHILD_ACTIVE_PROBE=child_idle alarm)" alarm

# The exemption: stalled but a child is actively working -> stay quiet.
ck "a busy child suppresses the stall alarm" \
   "$(FM_SECONDMATE_PROGRESS_GRACE=1800 FM_SECONDMATE_CHILD_ACTIVE_PROBE=child_busy alarm)" quiet

# The exemption must not resurrect an alarm on a NOT-stalled secondmate: a busy
# child on a moving/idle secondmate is still quiet, and so is a moving one with
# no busy child.
touch "$HOME_D/state/t1.turn-ended"   # fresh progress -> not stalled
ck "not stalled stays quiet even with a busy child" \
   "$(FM_SECONDMATE_PROGRESS_GRACE=1800 FM_SECONDMATE_CHILD_ACTIVE_PROBE=child_busy alarm)" quiet
ck "not stalled stays quiet with no busy child" \
   "$(FM_SECONDMATE_PROGRESS_GRACE=1800 FM_SECONDMATE_CHILD_ACTIVE_PROBE=child_idle alarm)" quiet

# The standalone default probe reports no active child, so the alarm equals the
# pure stall when the watcher does not override the probe.
touch -t 202601010000 "$HOME_D/state/t1.meta" "$HOME_D/state/t1.status" "$HOME_D/state/t1.turn-ended"
ck "default probe (no override) alarms on a genuine stall" \
   "$(unset FM_SECONDMATE_CHILD_ACTIVE_PROBE; FM_SECONDMATE_PROGRESS_GRACE=1800 alarm)" alarm

# --- fm_child_state_is_healthy ----------------------------------------------
# The pure state-set that broadens the exemption from busy-only to healthy/waiting.
# A child that finished its run and is waiting on captain/CI/merge is parked, done
# or paused - never working - yet its subtree is healthy, so these suppress. A
# blocked or failed child surfaces through its own status wake, and an unknown
# state is unreadable, so none of those suppress. Accepts a full fm-crew-state
# line OR a bare state word.
healthy() { fm_child_state_is_healthy "$1" && echo healthy || echo not; }

ck "working suppresses"                "$(healthy 'state: working · source: run-step · x')" healthy
ck "parked (waiting) suppresses"       "$(healthy 'state: parked · source: pane · x')"      healthy
ck "done (waiting on merge) suppresses" "$(healthy 'state: done · source: status-log · x')" healthy
ck "paused (external wait) suppresses" "$(healthy 'state: paused · source: pane · x')"      healthy
ck "blocked does NOT suppress"         "$(healthy 'state: blocked · source: status-log')"   not
ck "failed does NOT suppress"          "$(healthy 'state: failed · source: run-step')"      not
ck "unknown does NOT suppress"         "$(healthy 'state: unknown · source: none')"         not
ck "bare state word is accepted"       "$(healthy done)"                                    healthy
ck "empty state does NOT suppress"     "$(healthy '')"                                      not

# --- fm_secondmate_child_ids ------------------------------------------------
# Lists the secondmate's non-secondmate children so the busy-child probe knows
# which crewmates to check.
CH=$(mktemp -d); trap 'rm -rf "$T" "$CH"' EXIT
mkdir -p "$CH/state"
: > "$CH/state/c1.meta"; printf 'kind=ship\n'       >> "$CH/state/c1.meta"
: > "$CH/state/c2.meta"; printf 'kind=scout\n'      >> "$CH/state/c2.meta"
: > "$CH/state/sm.meta"; printf 'kind=secondmate\n' >> "$CH/state/sm.meta"
ck "child ids list ship and scout, not the secondmate" \
   "$(fm_secondmate_child_ids "$CH" | LC_ALL=C sort | paste -sd, -)" "c1,c2"
ck "child ids on an unreadable home are empty" \
   "$(fm_secondmate_child_ids "" | wc -l | tr -d ' ')" 0

printf -- '---\n%d passed, %d failed\n' "$PASS" "$FAIL"
[ "$FAIL" -eq 0 ]
