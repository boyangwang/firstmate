#!/usr/bin/env bash
# Revive one crewmate whose harness session exited, IN PLACE.
# Usage: fm-revive.sh <task-id> [--dry-run]
#
# In place is the whole point. The exited session left its endpoint, worktree,
# branch, commits, and any running no-mistakes validation completely intact - only
# the agent process is gone. So this script types the harness's own
# `--resume <session-id>` form into that same endpoint and steers the resumed
# agent back to its parked step. It never allocates a worktree, never calls
# treehouse or any other worktree provider, and never creates a second task: a
# fresh spawn would split one task across two copies of its work and put two
# agents on one validation run.
#
# What it refuses, loudly, rather than guessing:
#   - a task whose endpoint does not show the exited-agent signature, including a
#     live agent (bin/fm-revive-lib.sh owns that two-fact test). Reviving a live
#     crewmate is the worst outcome available here, so anything short of proof is
#     a refusal;
#   - a FINISHED worker: the task reported a result (a `done:` or `failed:` last
#     status line) AND state/<id>.agent-exit records a clean `exit=0` self-exit.
#     That pair wears the same endpoint signature as a death, and resuming it
#     would put a finished worker back onto finished work. Both facts are
#     required, and every uncertainty stays revivable: `needs-decision:` and
#     `blocked:` mean the crew is PARKED awaiting firstmate (dying there is worth
#     reviving), and a signalled, absent, or unreadable exit record is no proof
#     of a clean finish. bin/fm-revive-lib.sh owns this rule and bin/fm-watch.sh
#     reads the same one for its wake wording;
#   - a task that has already been revived FM_REVIVE_MAX times (default 1). A
#     second death on the same task is a real blocker for the captain, not another
#     silent retry. The refusal records `blocked:` on the task's durable log so the
#     escalation survives even if this output is lost;
#   - kind=secondmate, which the secondmate-provisioning skill owns;
#   - a harness with no recorded in-place resume form, and any conflict between the
#     recorded harness and the banner the endpoint actually printed;
#   - a missing worktree, because there is then nothing intact to resume into.
#
# Exit codes, one per distinguishable outcome so a caller can branch on them:
#   0  revived;
#   1  usage or environment error;
#   2  nothing to revive (no exited-agent signature);
#   3  revival budget spent (escalate to the captain);
#   4  the relaunch was typed but no agent came back;
#   5  refused: the task reported a result and its agent then exited cleanly, so
#      this is a finished worker rather than a death to revive;
#   6  the relaunch could not be typed at all (the backend send failed); the
#      session is still exited and no revival was spent;
#   7  the agent came back but the follow-up steer did not land; resend it.
#
# Tunables: FM_REVIVE_MAX (revivals allowed per task, default 1),
# FM_REVIVE_WAIT (seconds to wait for the resumed agent, default 45),
# FM_REVIVE_CAPTURE_LINES (banner scan depth, default 60),
# FM_REVIVE_SEND_BIN (the steer sender; overridable so tests can drive the whole
# revival without a real composer, exactly as FM_CREW_STATE_BIN does for the
# crew-state reader).
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

usage() {
  sed -n '2,54p' "$0" | sed 's/^# \{0,1\}//'
}

case "${1:-}" in
  -h|--help) usage; exit 0 ;;
esac

FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
SUB_HOME_MARKER=".fm-secondmate-home"

# shellcheck source=bin/fm-wake-lib.sh
. "$SCRIPT_DIR/fm-wake-lib.sh"
# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"
# shellcheck source=bin/fm-revive-lib.sh
. "$SCRIPT_DIR/fm-revive-lib.sh"
# shellcheck source=bin/fm-classify-lib.sh
. "$SCRIPT_DIR/fm-classify-lib.sh"
# shellcheck source=bin/fm-gate-refuse-lib.sh
. "$SCRIPT_DIR/fm-gate-refuse-lib.sh"
# Fail closed before any fleet mutation: a no-mistakes gate agent must never
# relaunch a direct report (see bin/fm-gate-refuse-lib.sh).
fm_refuse_if_gate_agent

ID=${1:-}
DRY_RUN=0
[ "${2:-}" = --dry-run ] && DRY_RUN=1
[ -n "$ID" ] || { echo "usage: fm-revive.sh <task-id> [--dry-run]" >&2; exit 1; }
[ -d "$STATE" ] || { echo "error: state dir '$STATE' is missing; cannot resolve task '$ID'" >&2; exit 1; }

META="$STATE/$ID.meta"
STATUS="$STATE/$ID.status"
[ -f "$META" ] || { echo "error: no metadata for task '$ID'; nothing to revive" >&2; exit 1; }

meta_value() {  # <key>
  grep "^$1=" "$META" 2>/dev/null | tail -1 | cut -d= -f2- || true
}

WT=$(meta_value worktree)
HARNESS=$(meta_value harness)
KIND=$(meta_value kind)
MODEL=$(meta_value model)
EFFORT=$(meta_value effort)
[ -n "$KIND" ] || KIND=ship
BACKEND=$(fm_backend_of_meta "$META")
TARGET=$(fm_backend_target_of_meta "$META")
LABEL="fm-$ID"

if [ "$KIND" = secondmate ]; then
  echo "error: task '$ID' is a secondmate; its recovery is owned by the secondmate-provisioning skill, not in-place crewmate revival" >&2
  exit 1
fi
[ -n "$TARGET" ] || { echo "error: task '$ID' records no backend endpoint; nothing to resume in place" >&2; exit 1; }
if [ -z "$WT" ] || [ ! -d "$WT" ]; then
  echo "error: task '$ID' has no surviving worktree at '${WT:-<unrecorded>}'; in-place revival needs the original worktree and will not allocate another" >&2
  exit 1
fi

# The finished-worker exclusion (bin/fm-revive-lib.sh owns the rule, and
# bin/fm-watch.sh's wake wording reads the same one). Checked before the lock,
# the endpoint read, and the counter, so a refusal here touches neither the pane
# nor state/<id>.revivals.
if fm_revive_finished_worker "$STATE" "$ID"; then
  echo "refusing: task '$ID' reported a result ($(last_status_line "$STATUS")) and its agent then exited cleanly on its own (exit=0 in state/$ID.agent-exit); that is a finished worker, not a session death." >&2
  echo "Peek the endpoint and tear it down, or reopen the task deliberately, instead of resuming a finished session onto finished work." >&2
  exit 5
fi

# One launch per task at a time. Deliberately the SAME lock bin/fm-spawn.sh takes,
# so a revival and a spawn for one task can never run concurrently.
REVIVE_LOCK="$STATE/.spawn-$ID.lock"
REVIVE_LOCK_HELD=0
release_lock() {
  [ "$REVIVE_LOCK_HELD" = 1 ] || return 0
  REVIVE_LOCK_HELD=0
  fm_lock_release "$REVIVE_LOCK" || true
}
trap release_lock EXIT
if ! fm_lock_try_acquire "$REVIVE_LOCK"; then
  echo "error: another launch for task '$ID' is in progress (pid ${FM_LOCK_HELD_PID:-unknown}); refusing to revive concurrently" >&2
  exit 1
fi
REVIVE_LOCK_HELD=1

# --- the signature ----------------------------------------------------------

SIG=$(fm_revive_exited_signature "$BACKEND" "$TARGET" "$LABEL" || true)
if [ -z "$SIG" ]; then
  echo "no exited-agent signature for task '$ID' at $TARGET: the endpoint is not a confidently agent-free pane showing a resume banner." >&2
  echo "Nothing to revive. If the worker is stuck rather than gone, use the stuck-crewmate-recovery playbook instead." >&2
  exit 2
fi
BANNER_CMD=${SIG%% *}
SESSION_ID=${SIG#* }

# The banner is authoritative for the session id; the recorded harness is
# authoritative for the launch form (it is what firstmate actually launched, and
# it survives a wrapper command name such as claude-secondmate). Require the two
# to agree before trusting either.
[ -n "$HARNESS" ] || HARNESS=$BANNER_CMD
case "$BANNER_CMD" in
  *"$HARNESS"*) ;;
  *)
    echo "error: task '$ID' records harness '$HARNESS' but its endpoint printed a '$BANNER_CMD' resume banner; refusing to resume on conflicting evidence" >&2
    exit 1
    ;;
esac
if ! fm_revive_supported_harness "$HARNESS"; then
  echo "error: no recorded in-place resume form for harness '$HARNESS'; the worker's session exited and needs the stuck-crewmate-recovery playbook instead of a guessed resume command" >&2
  exit 1
fi

SUB_DOMAIN=0
[ -f "$FM_HOME/$SUB_HOME_MARKER" ] && SUB_DOMAIN=1
RESUME_CMD=$(fm_revive_resume_command "$HARNESS" "$SESSION_ID" "$SUB_DOMAIN" "$MODEL" "$EFFORT") || {
  echo "error: could not build a resume command for harness '$HARNESS'" >&2
  exit 1
}
# The revived session records its own end through the same clause every spawn
# launch carries (bin/fm-launch-flags-lib.sh), so state/<id>.agent-exit's newest
# line always describes the session that is actually running - which is what the
# finished-worker rule above reads as current evidence.
RESUME_CMD="$RESUME_CMD$(fm_launch_exit_capture_clause "$STATE/$ID.agent-exit")"

# --- revival budget ---------------------------------------------------------

PRIOR=$(fm_revive_count "$STATE" "$ID")
if [ "$PRIOR" -ge "$FM_REVIVE_MAX" ]; then
  if [ "$DRY_RUN" = 0 ]; then
    printf 'blocked: worker session exited again after %s in-place revival(s) on this task; needs a decision rather than another retry\n' "$PRIOR" >> "$STATUS"
  fi
  echo "refusing: task '$ID' has already been revived $PRIOR time(s) (limit $FM_REVIVE_MAX) and its session died again." >&2
  echo "This is a real blocker: report it with the evidence instead of retrying." >&2
  exit 3
fi

if [ "$DRY_RUN" = 1 ]; then
  echo "would revive $ID harness=$HARNESS session=$SESSION_ID target=$TARGET worktree=$WT"
  echo "would run: $RESUME_CMD"
  exit 0
fi

# --- revive -----------------------------------------------------------------

COUNT=$(fm_revive_count_bump "$STATE" "$ID")
# The budget is spent by the relaunch itself, so a send that never reached the
# endpoint must not charge the task for it - otherwise the next genuine death
# refuses on a revival that was never typed. Checked explicitly rather than left
# to `set -e`, which would abort here with the adapter's own status and no record.
if ! fm_backend_send_text_line "$BACKEND" "$TARGET" "$RESUME_CMD" "$LABEL"; then
  if fm_revive_count_set "$STATE" "$ID" "$PRIOR"; then
    printf 'working: the exited worker session could not be revived - typing the resume command into %s failed, so no relaunch was attempted and the revival budget is untouched\n' "$TARGET" >> "$STATUS"
    echo "error: could not type the resume command for '$ID' into $TARGET via backend '$BACKEND'; the session is still exited and no revival was spent" >&2
  else
    printf 'blocked: the exited worker session could not be revived - typing the resume command into %s failed AND the revival count could not be rolled back to %s, so this task may be refused as already revived\n' "$TARGET" "$PRIOR" >> "$STATUS"
    echo "error: could not type the resume command for '$ID' into $TARGET via backend '$BACKEND', and restoring state/$ID.revivals to $PRIOR also failed; the recorded count now charges a relaunch that was never typed" >&2
  fi
  exit 6
fi

# Wait for a real agent process to come back before steering it, so the steer is
# never typed into the shell that is still sitting there.
WAIT_SECS=${FM_REVIVE_WAIT:-45}
case "$WAIT_SECS" in ''|*[!0-9]*) WAIT_SECS=45 ;; esac
waited=0
agent_state=$(fm_backend_agent_state "$BACKEND" "$TARGET" 2>/dev/null || true)
while [ "$agent_state" != alive ] && [ "$waited" -lt "$WAIT_SECS" ]; do
  sleep 1
  waited=$(( waited + 1 ))
  agent_state=$(fm_backend_agent_state "$BACKEND" "$TARGET" 2>/dev/null || true)
done
if [ "$agent_state" != alive ]; then
  printf 'blocked: in-place revival of the exited worker session did not come back up after %ss (endpoint %s)\n' "$WAIT_SECS" "$TARGET" >> "$STATUS"
  echo "error: typed the resume command for '$ID' but no agent process came back within ${WAIT_SECS}s (endpoint state: ${agent_state:-unreadable})" >&2
  exit 4
fi

# Record the revival on the durable log BEFORE steering: if the steer fails, the
# fact that the session died and was resumed must still be on the record.
printf 'working: agent session exited and was revived in place (revival %s of %s), same worktree and branch\n' "$COUNT" "$FM_REVIVE_MAX" >> "$STATUS"

STEER="Your agent session exited and firstmate resumed it in place - same worktree, same branch, all commits intact. Re-read your instructions, check whether a validation run is still active and parked at a gate, and continue from there; do not start a new worktree, branch, or validation run."
release_lock
if FM_HOME="$FM_HOME" "${FM_REVIVE_SEND_BIN:-$SCRIPT_DIR/fm-send.sh}" "$ID" "$STEER"; then
  echo "revived $ID harness=$HARNESS session=$SESSION_ID revival=$COUNT/$FM_REVIVE_MAX target=$TARGET worktree=$WT"
else
  echo "revived $ID harness=$HARNESS session=$SESSION_ID revival=$COUNT/$FM_REVIVE_MAX target=$TARGET worktree=$WT (the follow-up steer did not land; send it again)" >&2
  exit 7
fi
