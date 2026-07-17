#!/usr/bin/env bash
# Shared wake classifier: the common source of truth for captain-relevant status
# tests, declared-external-wait vocabulary, and the working/paused absorb
# classification that makes no-verb signal and stale-pane wakes safe to absorb.
# Sourced by BOTH the always-on watcher
# (bin/fm-watch.sh) and the away-mode daemon (bin/fm-supervise-daemon.sh) so the
# overlapping triage policy lives in one place instead of two copies that can
# drift apart.
#
# Most functions are pure, side-effect-free reads of status files: each takes
# what it needs as arguments and touches no globals beyond the optional
# FM_CAPTAIN_RE override. Consumers layer their own dedup/marker state on top (the
# daemon keeps its escalation-digest seen-markers; the watcher keeps its .seen-*
# signatures).
#
# The one exception is the absorb classification (crew_absorb_class and its
# working/paused wrappers). It is NOT a pure status-file read: it reuses
# bin/fm-crew-state.sh, which may make a bounded no-mistakes call, to decide
# whether a crew that just stopped its turn or went stale is working, deliberately
# paused, or neither. Callers run it ONLY on no-verb signal handling and first
# sighting of a stale hash, never on every wake, so the per-wake triage stays
# cheap.

# Directory of this library, used to locate the sibling fm-crew-state.sh reader.
# Resolved at source time from BASH_SOURCE so it works whether sourced by a
# bin/ script (which sets its own SCRIPT_DIR) or directly by a test.
_FM_CLASSIFY_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd 2>/dev/null)" || _FM_CLASSIFY_LIB_DIR="."

# The crew current-state reader used for the "provably working" decision.
# Overridable so tests can stub the run-step/pane verdict without a real worktree
# or no-mistakes install; absent, it points at the real sibling script.
FM_CREW_STATE_BIN="${FM_CREW_STATE_BIN:-$_FM_CLASSIFY_LIB_DIR/fm-crew-state.sh}"

# Captain-relevant status verbs. A status line carrying any of these is work
# firstmate must see. Lines without these verbs are no-verb signals: the watcher
# absorbs them only with positive provably-working evidence, while the daemon uses
# its away-mode classification. FM_CAPTAIN_RE overrides the whole set when a home
# needs a custom verb vocabulary; absent, this default applies.
FM_CLASSIFY_CAPTAIN_RE_DEFAULT='done:|needs-decision:|blocked:|failed:|PR ready|checks green|ready in branch|merged'

# The deliberate-external-wait verb. A crew (or firstmate steering it) appends
#   paused: <reason>
# to declare it is intentionally idling on a KNOWN external dependency - an
# upstream release, a vendor rate-limit reset, a scheduled window. Unlike
# `blocked:` (stuck, firstmate must help) an idle `paused:` pane is EXPECTED, so
# the stale path absorbs it instead of escalating a possible wedge. It is
# deliberately NOT in the captain-relevant set above: a pause is a "stop
# wedge-nagging this idle pane" signal, not work to keep surfacing. This constant
# is the ONE definition of the verb; both the watcher and the daemon read it here
# (status_is_paused) rather than hardcoding the literal, so the vocabulary cannot
# drift between the two consumers. FM_CLASSIFY_PAUSED_VERB overrides it.
FM_CLASSIFY_PAUSED_VERB_DEFAULT='paused'

# Bounded re-surface cadence for a declared pause. Far longer than the wedge
# threshold (FM_STALE_ESCALATE_SECS, default 240s) so a deliberate wait is not
# nagged like a wedge, yet finite so a forgotten pause cannot rot invisibly - it
# re-surfaces once for a recheck every window. One hour by default; both consumers
# read FM_PAUSE_RESURFACE_SECS with this default so the cadence has one owner.
# shellcheck disable=SC2034 # Read by the watcher and daemon (fm-watch.sh, fm-supervise-daemon.sh), not this lib.
FM_PAUSE_RESURFACE_SECS_DEFAULT=3600

# The resolution verb and durable-backlog-transfer verb that CLOSE a keyed
# status decision opened by needs-decision or blocked. See status_open_decisions
# below for the status-fold contract. The transfer verb is written only after
# fm-decision-hold.sh has verified the corresponding captain-held backlog item.
FM_CLASSIFY_RESOLVE_VERB_DEFAULT='resolved'
FM_CLASSIFY_CAPTAIN_HELD_VERB_DEFAULT='captain-held'

# Return the last non-blank line of a status file (empty if missing/blank).
last_status_line() {
  local f=$1
  [ -e "$f" ] || return 0
  grep -v '^[[:space:]]*$' "$f" 2>/dev/null | tail -1
}

# 0 if the given (last) status line matches a captain-relevant verb.
status_is_captain_relevant() {
  local line=$1 verb
  [ -n "$line" ] || return 1
  status_is_paused "$line" && return 1
  if [ -z "${FM_CAPTAIN_RE+x}" ]; then
    verb=$(status_line_verb "$line")
    case "$verb" in
      done|needs-decision|blocked|failed) return 0 ;;
    esac
  fi
  printf '%s' "$line" | grep -qiE "${FM_CAPTAIN_RE:-$FM_CLASSIFY_CAPTAIN_RE_DEFAULT}"
}

# 0 if a status line's leading verb is the pause verb (paused: <reason>). A pure
# read of the line itself, so the daemon's classify_stale can reuse the last line
# it already read without a fm-crew-state.sh call. Matches only the verb before the
# first colon, so a reason mentioning "paused" elsewhere does not false-match.
status_is_paused() {  # <status-line>
  local line=$1 verb
  [ -n "$line" ] || return 1
  verb=$(status_line_verb "$line")
  [ "$verb" = "${FM_CLASSIFY_PAUSED_VERB:-$FM_CLASSIFY_PAUSED_VERB_DEFAULT}" ]
}

# --- secondmate tasking deadline ---------------------------------------------
#
# A secondmate is idle BY CHARTER, so idleness is never evidence of trouble and
# the stale-pane backbone deliberately exempts it. That exemption is correct with
# an empty queue and catastrophic with outstanding work: on 2026-07-15 a tasked
# secondmate sat in opencode PLAN MODE all night - it could not write a file, said
# nothing, and produced nothing, while the captain slept. Nothing woke firstmate.
#
# This layer is the answer, and it deliberately DOES NOT LOOK AT THE PANE. Pane
# state cannot decide this: opencode renders "esc interrupt" in plan mode, which
# BUSY_REGEX reads as busy, so a pane-based check scores a paralysed agent as
# healthy and working. That is why simply deleting the stale-loop exemption would
# NOT have caught that night. Instead this measures the only thing that cannot
# lie: work was routed at T, and by T+grace the secondmate has produced no
# evidence of having acted.
#
# Evidence of acting, any one of which clears the deadline:
#   - it wrote its status file after being tasked (it reported), or
#   - it spawned/updated a task in its own home after being tasked (it delegated).
# Deliberately NOT evidence: a busy-looking pane, a live process, or the send
# itself succeeding. A message SENT is not a job STARTED.
#
# Cause-agnostic by design: plan mode, a wedge, a crash, a confused model, or a
# swallowed brief all present identically as "tasked and silent", so this one
# check covers every one of them without detecting any of them specifically.
FM_SECONDMATE_TASK_GRACE_DEFAULT=900

# 0 when a secondmate was tasked and has shown no evidence of acting within the
# grace window. Pure filesystem reads; no pane capture, no backend call.
fm_secondmate_tasking_stalled() {  # <task-id> <state-dir> [<home>]
  local task=$1 state=$2 home=${3:-} tasked_f="$2/$1.tasked"
  local tasked_at now grace m

  [ -e "$tasked_f" ] || return 1          # never tasked -> resting -> healthy
  tasked_at=$(cat "$tasked_f" 2>/dev/null || echo 0)
  case "$tasked_at" in ''|*[!0-9]*) return 1 ;; esac

  # It reported after being tasked.
  [ -e "$state/$task.status" ] && [ "$state/$task.status" -nt "$tasked_f" ] && return 1

  # It delegated after being tasked: any task meta in ITS OWN home is newer than
  # the tasking. Its own meta lives in the PARENT home, so this cannot self-match.
  if [ -n "$home" ] && [ -d "$home/state" ]; then
    for m in "$home"/state/*.meta; do
      [ -e "$m" ] || continue
      [ "$m" -nt "$tasked_f" ] && return 1
    done
  fi

  now=$(date +%s)
  grace=${FM_SECONDMATE_TASK_GRACE:-$FM_SECONDMATE_TASK_GRACE_DEFAULT}
  [ "$(( now - tasked_at ))" -ge "$grace" ]
}

# --- durable keyed decisions ------------------------------------------------
#
# The status stream is an append-only EVENT log. Reading it last-event-wins
# (last_status_line above) cannot represent "an earlier decision is still open
# after a later, unrelated event": a subsequent done/paused/working line silently
# masks a still-open needs-decision. status_open_decisions is the ONE authoritative
# statement of the status-fold contract that fixes this - a needs-decision/blocked
# line OPENS a keyed decision, and only an explicit resolution or a verified
# captain-held backlog transfer referencing that key CLOSES it; a later unrelated
# terminal line never clears an open captain decision.
#
# Decision key grammar (backward-compatible with the existing "<verb>: <note>"
# format): an OPTIONAL "[key=<slug>]" token sits between the verb and the colon,
#   needs-decision [key=api-shape]: <summary>
#   resolved       [key=api-shape]: <how it was decided>
# A line with no token uses the key "default", preserving the historical
# one-open-decision-per-task behavior (a bare "resolved:" closes "default").
# The three parsers are pure reads of a single line; the verb parser strips any
# key token before the colon so the leading word is recovered cleanly.
status_line_verb() {  # <status-line> -> leading verb word
  local v=${1%%:*}
  v=${v%%\[key=*}
  v=${v#"${v%%[![:space:]]*}"}
  v=${v%"${v##*[![:space:]]}"}
  printf '%s' "$v"
}
status_line_note() {  # <status-line> -> text after the first colon, trimmed
  case "$1" in
    *:*) local n=${1#*:}; printf '%s' "${n#"${n%%[![:space:]]*}"}" ;;
    *) printf '%s' "$1" ;;
  esac
}
_fm_decision_key() {  # <status-line> -> key slug, or "default" when no token
  local prefix=${1%%:*} k
  case "$prefix" in
    *\[key=*\]*)
      k=${prefix#*\[key=}
      k=${k%%\]*}
      case "$k" in
        ''|*[!A-Za-z0-9._-]*) return 1 ;;
        *) printf '%s' "$k" ;;
      esac
      ;;
    *) printf 'default' ;;
  esac
}
# Drop the record for <key> from a newline-terminated "<key>\t<verb>\t<note>" set.
# Portable (no associative arrays) so the fold runs on bash 3.2 as well as 4+.
_fm_decision_drop() {  # <open-set> <key>
  local set=$1 key=$2 line out=''
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    case "$line" in
      "$key"$'\t'*) : ;;
      *) out="${out}${line}"$'\n' ;;
    esac
  done <<EOF
$set
EOF
  printf '%s' "$out"
}
# Fold the WHOLE status stream into the set of decisions still open. Prints one
# TAB-separated "<key>\t<verb>\t<summary>" line per still-open decision, in
# most-recently-opened-last order; prints nothing when none are open. Pure read of
# the file, no globals beyond the optional FM_CLASSIFY_RESOLVE_VERB override. This
# is the durable open-set the fleet snapshot and any point-in-time consumer must use
# instead of trusting the last status line.
status_open_decisions() {  # <status-file>
  local f=$1 line verb key note resolve held open='' stripped
  [ -f "$f" ] || return 0
  resolve=${FM_CLASSIFY_RESOLVE_VERB:-$FM_CLASSIFY_RESOLVE_VERB_DEFAULT}
  held=${FM_CLASSIFY_CAPTAIN_HELD_VERB:-$FM_CLASSIFY_CAPTAIN_HELD_VERB_DEFAULT}
  while IFS= read -r line || [ -n "$line" ]; do
    stripped=${line//[[:space:]]/}
    [ -n "$stripped" ] || continue
    verb=$(status_line_verb "$line")
    key=$(_fm_decision_key "$line") || continue
    case "$verb" in
      needs-decision|blocked)
        note=$(status_line_note "$line")
        open=$(_fm_decision_drop "$open" "$key")
        [ -n "$open" ] && open="${open}"$'\n'
        open="${open}${key}"$'\t'"${verb}"$'\t'"${note}"$'\n'
        ;;
      "$resolve"|"$held")
        open=$(_fm_decision_drop "$open" "$key")
        [ -n "$open" ] && open="${open}"$'\n'
        ;;
    esac
  done < "$f"
  printf '%s' "$open"
}

# Fold material routed-work phases in the same keyed event stream.
# A working or declared-pause event opens or replaces one phase for its key.
# A later done, failed, needs-decision, blocked, or resolved event carrying that
# key closes the phase, because it has moved to a terminal or separately tracked
# state.
# A bare legacy event uses the default key, preserving one-phase behavior.
# This fold is evidence about whether a parent event was explicitly superseded.
# It is never authoritative current crew state, and consumers must not let an open
# phase outrank a structured home snapshot or fm-crew-state result.
_fm_status_open_activities_stream() {
  local line verb key note resolve held open='' stripped pause
  resolve=${FM_CLASSIFY_RESOLVE_VERB:-$FM_CLASSIFY_RESOLVE_VERB_DEFAULT}
  held=${FM_CLASSIFY_CAPTAIN_HELD_VERB:-$FM_CLASSIFY_CAPTAIN_HELD_VERB_DEFAULT}
  pause=${FM_CLASSIFY_PAUSED_VERB:-$FM_CLASSIFY_PAUSED_VERB_DEFAULT}
  while IFS= read -r line || [ -n "$line" ]; do
    stripped=${line//[[:space:]]/}
    [ -n "$stripped" ] || continue
    verb=$(status_line_verb "$line")
    key=$(_fm_decision_key "$line") || continue
    case "$verb" in
      working|"$pause")
        note=$(status_line_note "$line")
        open=$(_fm_decision_drop "$open" "$key")
        [ -n "$open" ] && open="${open}"$'\n'
        open="${open}${key}"$'\t'"${verb}"$'\t'"${note}"$'\n'
        ;;
      done|failed|needs-decision|blocked|"$resolve"|"$held")
        open=$(_fm_decision_drop "$open" "$key")
        [ -n "$open" ] && open="${open}"$'\n'
        ;;
    esac
  done
  printf '%s' "$open"
}

status_open_activities() {  # <status-file-or-dash>
  local f=$1
  if [ "$f" = - ]; then
    _fm_status_open_activities_stream
    return 0
  fi
  [ -f "$f" ] || return 0
  _fm_status_open_activities_stream < "$f"
}

# task id from a recorded window target, falling back to the tmux-shaped
# "<session>:fm-<id>" form when no metadata state is available.
window_to_task() {
  local w=$1 state=${2:-${STATE:-${FM_STATE_OVERRIDE:-}}} meta mw mt t
  if [ -n "$state" ]; then
    for meta in "$state"/*.meta; do
      [ -e "$meta" ] || continue
      mw=$(grep '^window=' "$meta" 2>/dev/null | tail -1 | cut -d= -f2- || true)
      mt=$(grep '^terminal=' "$meta" 2>/dev/null | tail -1 | cut -d= -f2- || true)
      [ "$mw" = "$w" ] || [ "$mt" = "$w" ] || continue
      t=$(basename "$meta")
      t=${t%.meta}
      printf '%s' "$t"
      return 0
    done
  fi
  t="${w##*:}"; t="${t#fm-}"; printf '%s' "$t"
}

# 0 (actionable) if ANY status file listed in a "signal:" wake carries a
# captain-relevant last line; 1 otherwise. Pass the space-separated file list that
# follows the "signal:" prefix. Non-.status arguments (e.g. .turn-ended markers,
# which never carry a verb) are skipped. A 1 here is NOT "benign" on its own: a
# no-verb signal (a bare turn-end, a working: note) is only benign when the crew is
# also provably working (signal_crew_provably_working below); otherwise it surfaces.
signal_reason_is_actionable() {  # <file> ...
  local f last
  for f in "$@"; do
    [ -e "$f" ] || continue
    case "$f" in *.status) ;; *) continue ;; esac
    last=$(last_status_line "$f")
    [ -n "$last" ] || continue
    status_is_captain_relevant "$last" && return 0
  done
  return 1
}

# Classify WHY an idle/stale crew MIGHT be safely absorbed instead of surfaced,
# from bin/fm-crew-state.sh's one authoritative current-state line
# ("state: <s> · source: <src> · <detail>"). Prints exactly one token:
#   working - an actively-running no-mistakes step (running/fixing/ci) or a busy
#             pane; the crew is legitimately mid-work on a static-looking pane
#             (e.g. waiting on CI);
#   paused  - the crew's authoritative current state is a declared external-wait
#             pause (paused:), which is EXPECTED to idle;
#   none    - neither, so the wake must surface (a stopped/finished/parked/failed/
#             torn-down/unknown crew, or an unreadable verdict).
# One fm-crew-state.sh read serves BOTH absorb reasons at once. Reading the state
# authoritatively (not the status log) is what keeps run-step precedence: a crew
# that appended paused: but then STARTED a run reports working, never paused.
# NOT a pure read: fm-crew-state.sh may make a bounded no-mistakes call, so callers
# run it only on no-verb signal and first-sighting stale paths, never every wake.
# FM_CREW_STATE_BIN lets tests stub the verdict.
crew_absorb_class() {  # <id>
  local id=$1 line state src
  [ -n "$id" ] || { printf 'none'; return; }
  line=$("$FM_CREW_STATE_BIN" "$id" 2>/dev/null) || true
  case "$line" in state:*) ;; *) printf 'none'; return ;; esac
  state=${line#state: }; state=${state%% *}
  if [ "$state" = paused ]; then printf 'paused'; return; fi
  if [ "$state" = working ]; then
    src=${line#*source: }; src=${src%% *}
    case "$src" in run-step|pane) printf 'working'; return ;; esac
  fi
  printf 'none'
}

# 0 if crew <id> shows POSITIVE evidence it is still working (crew_absorb_class
# reports `working`). This is the "provably working" predicate at the heart of
# absorb-only-when-provably-working: a no-verb turn-end or stale wake is absorbed
# ONLY when this returns 0, and SURFACED otherwise (the crew may be done, waiting
# on a decision, or wedged). For stale panes it is checked before trusting the
# status log so a pre-validation captain-relevant line does not override an active
# run. See crew_absorb_class for the exact working/paused/none decision.
crew_is_provably_working() {  # <id>
  [ "$(crew_absorb_class "$1")" = working ]
}

# 0 if crew <id>'s authoritative current state is a declared external-wait pause.
# The stale path absorbs such a crew (on a long re-surface cadence) instead of
# escalating a possible wedge.
crew_is_paused() {  # <id>
  [ "$(crew_absorb_class "$1")" = paused ]
}

# 0 (benign/absorb) if EVERY task referenced by a no-verb "signal:" wake is provably
# working; 1 (actionable/surface) if any is not, or no task can be resolved. Pass the
# same space-separated file list as signal_reason_is_actionable. Files are mapped to
# task ids by stripping the .status / .turn-ended suffix; a no-verb wake with nothing
# provably working must surface, so an empty/unresolvable list returns 1.
signal_crew_provably_working() {  # <file> ...
  local f base task seen=""
  for f in "$@"; do
    base=${f##*/}
    case "$base" in
      *.status)     task=${base%.status} ;;
      *.turn-ended) task=${base%.turn-ended} ;;
      *)            continue ;;
    esac
    [ -n "$task" ] || continue
    case " $seen " in *" $task "*) continue ;; esac
    seen="$seen $task"
    crew_is_provably_working "$task" || return 1
  done
  [ -n "$seen" ] || return 1
  return 0
}

# 0 (terminal/actionable) if a stale window's last status line is
# captain-relevant; 1 otherwise, including the no-status case. A 1 only means
# "non-terminal"; the always-on watcher then applies crew_is_provably_working,
# while the away-mode daemon applies its persistence recheck.
stale_is_terminal() {  # <window> <state>
  local win=$1 state=$2 last
  last=$(last_status_line "$state/$(window_to_task "$win" "$state").status")
  [ -n "$last" ] && status_is_captain_relevant "$last"
}

# Print "<file>\t<task>\t<last-line>" for every state/*.status whose last line is
# captain-relevant. This is the cheap fleet-scan both supervisors run as a
# catch-all backstop for a captain-relevant status the per-wake path might miss.
# No dedup is applied here: each consumer dedupes against its own seen-state (the
# daemon against .subsuper-seen-status-*, the watcher against .seen-* signatures).
scan_captain_relevant_statuses() {  # <state>
  local state=$1 f last task
  for f in "$state"/*.status; do
    [ -e "$f" ] || continue
    last=$(last_status_line "$f")
    status_is_captain_relevant "$last" || continue
    task=$(basename "$f"); task="${task%.status}"
    printf '%s\t%s\t%s\n' "$f" "$task" "$last"
  done
  return 0
}

# --- secondmate progress deadline (continuation supervision) ----------------
#
# ONE-OWNER doc for the secondmate progress-stall rule and its busy-child
# exemption. The stale backbone exempts kind=secondmate outright (an idle
# secondmate is healthy by charter), so a secondmate that starts work, delegates
# to crewmates, and THEN wedges - with its children stuck - is invisible:
# nothing in its own home moves and the charter exemption silences its pane.
# Observed repeatedly: 40+ minutes of silence with crewmates in flight, surfaced
# by the captain rather than by supervision.
#
# Progress = something in the secondmate's OWN home moved: a task meta (it
# spawned or re-spawned a crewmate), a task status write (a crewmate reported a
# phase), or a turn-end marker (a crewmate completed a turn - the frequent one).
# Deliberately NOT progress: watcher internals (.last-watcher-beat and other
# dotfiles), which tick whether or not any work happens and would let a wedge
# look alive forever. Deliberately NOT the pane: the pane lies (opencode's plan
# mode prints "esc interrupt" where it cannot write).
#
# Scoped so idleness stays healthy: it fires ONLY when the home holds at least
# one task meta. An empty queue is a resting state and never alarms - this ADDS
# coverage for a WORKING secondmate and never re-litigates the charter exemption,
# which is right for an idle one and was only ever wrong for a working one.
FM_SECONDMATE_PROGRESS_GRACE_DEFAULT=1800

# mtime in epoch seconds, portable across BSD/GNU stat (same shape as
# fm_path_mtime in fm-wake-lib.sh; kept local so this lib stays standalone).
fm_classify_mtime() {  # <path>
  if [ "$(uname)" = Darwin ]; then
    stat -f %m "$1" 2>/dev/null
  else
    stat -c %Y "$1" 2>/dev/null
  fi
}

# 0 when a secondmate has work in flight in its own home but nothing there has
# moved within the progress grace. Pure filesystem reads; no pane capture, no
# backend call. Returns 1 (healthy) when it has no work, when work is moving, or
# when the home cannot be read (never invent an alarm from an unreadable home).
# Positional args are <task-id> <state-dir> <home>; only the home is read (the
# id/state keep the signature parallel to the pane-stale callers).
fm_secondmate_progress_stalled() {  # <task-id> <state-dir> <home>
  local home=${3:-} newest=0 have_work=1 now grace f mt
  [ -n "$home" ] && [ -d "$home/state" ] || return 1   # no home to read -> cannot judge
  for f in "$home"/state/*.meta; do
    [ -e "$f" ] || continue
    have_work=0
  done
  [ "$have_work" -eq 0 ] || return 1                   # empty queue -> resting -> healthy
  for f in "$home"/state/*.meta "$home"/state/*.status "$home"/state/*.turn-ended; do
    [ -e "$f" ] || continue
    mt=$(fm_classify_mtime "$f")
    case "$mt" in ''|*[!0-9]*) continue ;; esac
    [ "$mt" -gt "$newest" ] && newest=$mt
  done
  [ "$newest" -gt 0 ] || return 1                      # nothing readable -> do not guess
  now=$(date +%s)
  grace=${FM_SECONDMATE_PROGRESS_GRACE:-$FM_SECONDMATE_PROGRESS_GRACE_DEFAULT}
  [ "$(( now - newest ))" -ge "$grace" ]
}

# Print one child crewmate task id per line from a secondmate's OWN home: every
# state/*.meta whose kind is not secondmate. Pure filesystem read; used by the
# busy-child exemption to find the crewmates a wedged-looking secondmate may
# actually be waiting on.
fm_secondmate_child_ids() {  # <home>
  local home=${1:-} f kind id
  [ -n "$home" ] && [ -d "$home/state" ] || return 0
  for f in "$home"/state/*.meta; do
    [ -e "$f" ] || continue
    kind=$(grep '^kind=' "$f" 2>/dev/null | tail -1 | cut -d= -f2- || true)
    [ "$kind" = secondmate ] && continue
    id=$(basename "$f"); id=${id%.meta}
    printf '%s\n' "$id"
  done
}

# Pure classifier for the healthy/waiting-child exemption. Given an fm-crew-state
# 'state: <s> ...' line OR a bare state word, 0 iff the child is in a recognized
# HEALTHY or WAITING state: working, parked, done, or paused. A child that
# finished its no-mistakes run and is waiting on captain/CI/merge is parked, done
# or paused - not working - yet is perfectly healthy, so all of these suppress the
# stall alarm. blocked and failed do NOT suppress (they surface through the
# child's own status wake), and unknown does NOT suppress (an unreadable state is
# no evidence of health, so stay conservative). One owner for the state-set so the
# watcher probe and its tests agree.
fm_child_state_is_healthy() {  # <state-line-or-word>
  local s=${1:-}
  s=${s#state: }
  s=${s%% *}
  case "$s" in
    working|parked|done|paused) return 0 ;;
    *) return 1 ;;
  esac
}

# The healthy-child probe used by the progress alarm. Given the secondmate's home,
# 0 iff at least one child crewmate is in a healthy or waiting state (see
# fm_child_state_is_healthy). Overridable so the watcher supplies its authoritative
# fm-crew-state-based probe (which resolves each child in its own home) and tests
# stub it. The standalone default reports "no healthy child", because this lib
# cannot probe live panes or runs; the watcher ALWAYS overrides it. Named
# indirection keeps the alarm decision in one testable place.
# shellcheck disable=SC2329 # Invoked indirectly via $FM_SECONDMATE_CHILD_ACTIVE_PROBE.
_fm_secondmate_no_active_child() { return 1; }

# 0 (ALARM) iff the secondmate has work in flight, nothing in its home moved
# within the grace, AND no child crewmate is in a healthy or waiting state. The
# healthy-child exemption is the false-positive fix, broadened from busy-only: a
# child mid-run or mid-generation IS progress even when the secondmate wrote no
# status (it fired 3x in one session on a healthy secondmate running a long
# pipeline), AND a child that finished its run and is idle waiting on
# captain/CI/merge is equally healthy - it is parked, done or paused, never
# working, and its .meta lingers in the secondmate's home until post-merge
# teardown, so the empty-queue exemption inside fm_secondmate_progress_stalled
# CANNOT cover it. Suppress on working|parked|done|paused; keep alarming through
# blocked/failed (they wake via the child's own status) and unknown (unreadable ->
# stay conservative). See fm_child_state_is_healthy for the one-owner state-set.
# Idle stays healthy via the empty-queue exemption. The probe is
# FM_SECONDMATE_CHILD_ACTIVE_PROBE (default: no healthy child, since this
# standalone lib cannot probe live panes); the watcher overrides it with its
# authoritative fm-crew-state-based probe.
fm_secondmate_progress_alarm() {  # <task-id> <state-dir> <home>
  local home=${3:-}
  fm_secondmate_progress_stalled "$@" || return 1
  "${FM_SECONDMATE_CHILD_ACTIVE_PROBE:-_fm_secondmate_no_active_child}" "$home" && return 1
  return 0
}

# --- model-independent PR merge auto-arm -------------------------------------
#
# ONE-OWNER doc for the merge-autodetect rule. A home detects a PR merge only if
# its watcher has an armed merge poll (state/<id>.check.sh plus a recorded pr= in
# meta), which historically existed ONLY when firstmate remembered to run
# fm-pr-check.sh. A harness that never runs it (e.g. a secondmate) was
# structurally blind to merges: its clone went stale and stale PRs piled up. The
# fix moves arming into the watcher (bin/fm-watch.sh autoarm_pr_polls), which on
# every slow-poll sweep arms any in-flight task that REPORTED a PR but has no
# poll yet - self-healing over already-open PRs, not just freshly-reported ones -
# and, on a detected merge, refreshes this home's clone through fm-fleet-sync.sh
# (bin/fm-watch.sh refresh_clone_after_merge). No reliance on the model
# remembering. The two functions below are the pure decision core.

# Print the FIRST GitHub PR URL a task's status stream reported, else nothing.
# The PR-ready signal always carries the canonical PR URL
# (https://github.com/<owner>/<repo>/pull/<n>), so one grep recovers it whatever
# words surround it ("done: PR <url> checks green", "PR ready ... <url>"). Pure
# read.
status_reported_pr_url() {  # <status-file>
  local f=${1:-}
  [ -f "$f" ] || return 0
  grep -oE 'https://github\.com/[A-Za-z0-9._-]+/[A-Za-z0-9._-]+/pull/[1-9][0-9]*' "$f" 2>/dev/null | head -1
}

# Print the PR URL and return 0 when a task needs its merge poll armed: its
# status reported a PR but no poll is armed yet - neither a recorded pr= in
# <meta-file> nor an existing <check-file>. Return 1 (print nothing) when no PR
# was reported or the poll is already armed. Pure reads; the watcher acts on a 0
# by invoking fm-pr-check.sh <id> <url>.
pr_autoarm_url() {  # <status-file> <meta-file> <check-file>
  local status=${1:-} meta=${2:-} check=${3:-} url
  [ -n "$check" ] && [ -e "$check" ] && return 1                    # already armed
  [ -n "$meta" ] && [ -f "$meta" ] && grep -q '^pr=' "$meta" 2>/dev/null && return 1
  url=$(status_reported_pr_url "$status")
  [ -n "$url" ] || return 1
  printf '%s' "$url"
}
