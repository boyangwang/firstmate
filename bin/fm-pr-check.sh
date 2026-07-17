#!/usr/bin/env bash
# Record a PR-ready task: store one validated canonical pr=<url> and GitHub's
# exact pr_head=<sha> when available, then atomically arm a static merge poll.
# The watcher check source is byte-for-byte bin/fm-pr-poll.sh; task and PR data
# live only in a private sidecar and are never interpolated into shell source.
#
# It also GATES on mergeability, because this script runs at exactly the moment
# firstmate is about to tell the captain a PR is ready to review, and a
# conflicted PR is not ready: the captain must never be the one who discovers a
# conflict. Conflicts here are routine and largely self-inflicted - no-mistakes'
# document step writes shared docs, so two tasks running concurrently in one repo
# can collide there even when their product code never overlaps. The meta and the
# poll are recorded FIRST and unconditionally, so a conflict never costs the
# recorded pr=/pr_head= that teardown's landed-work check depends on; only the
# "ready for review" claim is blocked, via exit 3. GitHub computes mergeability
# asynchronously and answers UNKNOWN until it finishes, so the gate polls briefly
# (FM_PR_MERGEABLE_TRIES x FM_PR_MERGEABLE_SLEEP; both 0/1 in tests) and treats a
# still-UNKNOWN answer as undeterminable, never as a pass it did not earn.
# FM_PR_MERGEABLE_TRIES=0 skips the gate entirely - no gh call, no poll, no exit 3
# - so callers that only want to arm the poll (the watcher, fm-pr-merge) stay
# unperturbed while a plain PR-ready check keeps the default budget.
# Usage: fm-pr-check.sh <task-id> <pr-url>
# Exit:  0 = armed; PR is clean against its base, or its state is undeterminable
#        3 = armed; PR CONFLICTS with its base - resolve it before review
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FM_ROOT="${FM_ROOT_OVERRIDE:-$(cd "$SCRIPT_DIR/.." && pwd)}"
FM_HOME="${FM_HOME:-${FM_ROOT_OVERRIDE:-$FM_ROOT}}"
STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"

# shellcheck source=bin/fm-pr-lib.sh
. "$SCRIPT_DIR/fm-pr-lib.sh"

if [ "$#" -ne 2 ]; then
  echo "error: invalid PR check request" >&2
  exit 2
fi
ID=$1
RAW_URL=$2
if ! fm_pr_task_id_valid "$ID" || ! fm_pr_url_parse "$RAW_URL"; then
  echo "error: invalid PR check request" >&2
  exit 2
fi
URL=$FM_PR_URL
OWNER=$FM_PR_OWNER
REPO=$FM_PR_REPO
NUMBER=$FM_PR_NUMBER

# Task-derived paths are constructed only after the canonical ID validation.
META="$STATE/$ID.meta"
if [ ! -f "$META" ] || [ -L "$META" ] || [ "$(fm_pr_file_link_count "$META")" != 1 ]; then
  echo "error: task metadata is unavailable" >&2
  exit 1
fi

# Neutralize any pre-fix poll before recording or arming this task. The
# migration never executes legacy artifacts and holds watcher exclusion while
# it quarantines or rebuilds them.
"$SCRIPT_DIR/fm-pr-check-migrate.sh" --checks-safe || exit 1
"$FM_ROOT/bin/fm-guard.sh" || true

WT=$(grep '^worktree=' "$META" | tail -1 | cut -d= -f2- || true)
PR_HEAD=
if [ -n "$WT" ] && [ -d "$WT" ] && command -v gh >/dev/null 2>&1; then
  if REMOTE_HEAD=$(cd "$WT" && gh pr view "$URL" --json headRefOid -q .headRefOid 2>/dev/null) \
    && fm_pr_head_valid "$REMOTE_HEAD"; then
    PR_HEAD=$REMOTE_HEAD
  fi
fi

META_TMP=
pr_check_cleanup() {
  fm_pr_poll_cleanup
  [ -z "$META_TMP" ] || rm -f -- "$META_TMP"
}
trap pr_check_cleanup EXIT
trap 'exit 1' HUP INT TERM
fm_pr_poll_prepare "$STATE" "$ID" "$URL" "$OWNER" "$REPO" "$NUMBER" "$SCRIPT_DIR/fm-pr-poll.sh" \
  || { echo "error: could not prepare PR poll" >&2; exit 1; }

META_DEVICE=$(fm_pr_file_device "$META") || exit 1
STATE_DEVICE=$(fm_pr_file_device "$STATE") || exit 1
[ "$META_DEVICE" = "$STATE_DEVICE" ] || { echo "error: task metadata is unavailable" >&2; exit 1; }
META_TMP=$(mktemp "$STATE/.fm-pr-meta.XXXXXX") || exit 1
while IFS= read -r line || [ -n "$line" ]; do
  case "$line" in
    pr=*|pr_head=*) ;;
    *) printf '%s\n' "$line" >> "$META_TMP" || exit 1 ;;
  esac
done < "$META"
printf 'pr=%s\n' "$URL" >> "$META_TMP" || exit 1
[ -z "$PR_HEAD" ] || printf 'pr_head=%s\n' "$PR_HEAD" >> "$META_TMP" || exit 1
chmod 0600 "$META_TMP" || exit 1
fm_pr_private_file_valid "$META_TMP" 600 "$STATE_DEVICE" || exit 1
fm_pr_metadata_identity_parse "$META_TMP" || exit 1
[ "$FM_PR_META_URL" = "$URL" ] && [ "$FM_PR_META_OWNER" = "$OWNER" ] \
  && [ "$FM_PR_META_REPO" = "$REPO" ] && [ "$FM_PR_META_NUMBER" = "$NUMBER" ] || exit 1
fm_pr_regular_destination_on_device_or_absent "$META" "$STATE_DEVICE" || exit 1
mv -f -- "$META_TMP" "$META" || exit 1
META_TMP=
fm_pr_private_file_valid "$META" 600 "$STATE_DEVICE" || exit 1
fm_pr_metadata_identity_parse "$META" || exit 1
[ "$FM_PR_META_URL" = "$URL" ] && [ "$FM_PR_META_OWNER" = "$OWNER" ] \
  && [ "$FM_PR_META_REPO" = "$REPO" ] && [ "$FM_PR_META_NUMBER" = "$NUMBER" ] || exit 1

fm_pr_poll_publish_prepared || {
  echo "error: could not publish PR poll" >&2
  exit 1
}
printf 'armed: state/%s.check.sh\n' "$ID"

# --- mergeability gate ------------------------------------------------------
# The poll and pr=/pr_head= are now recorded regardless of what follows. Only the
# "ready for review" claim is gated: a CONFLICTING PR exits 3 so firstmate never
# tells the captain a conflicted PR is ready. A clean or undeterminable PR exits 0
# silently; the conflict banner is the only output, so the arming contract above
# is unchanged for every existing caller. GitHub answers UNKNOWN (not yet
# computed) until it resolves, so poll rather than trust the first read.
FM_PR_MERGEABLE_TRIES="${FM_PR_MERGEABLE_TRIES:-5}"
FM_PR_MERGEABLE_SLEEP="${FM_PR_MERGEABLE_SLEEP:-2}"
case "$FM_PR_MERGEABLE_TRIES" in ''|*[!0-9]*) FM_PR_MERGEABLE_TRIES=5 ;; esac
case "$FM_PR_MERGEABLE_SLEEP" in ''|*[!0-9]*) FM_PR_MERGEABLE_SLEEP=2 ;; esac
MERGEABLE=UNKNOWN
if [ "$FM_PR_MERGEABLE_TRIES" -gt 0 ] && [ -n "$WT" ] && [ -d "$WT" ] && command -v gh >/dev/null 2>&1; then
  i=0
  while [ "$i" -lt "$FM_PR_MERGEABLE_TRIES" ]; do
    MERGEABLE=$(cd "$WT" && gh pr view "$URL" --json mergeable -q .mergeable 2>/dev/null || echo UNKNOWN)
    [ -n "$MERGEABLE" ] || MERGEABLE=UNKNOWN
    [ "$MERGEABLE" = UNKNOWN ] || break
    i=$((i + 1))
    [ "$i" -lt "$FM_PR_MERGEABLE_TRIES" ] || break
    sleep "$FM_PR_MERGEABLE_SLEEP"
  done
fi

if [ "$MERGEABLE" = CONFLICTING ]; then
  cat >&2 <<EOF
PR CONFLICTS WITH ITS BASE - NOT READY FOR THE CAPTAIN
  $URL
  Do not tell the captain this is ready to review; the captain must never be the
  one who finds a conflict. Steer the CREWMATE to fetch, rebase onto the base
  branch, resolve, re-run the suite to prove the rebase broke nothing, and
  force-push its own branch. Never resolve it yourself - that is a write to a
  project. The merge poll and pr= are already recorded; this exit blocks only the
  ready-for-review claim.
EOF
  exit 3
fi
