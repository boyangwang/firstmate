#!/usr/bin/env bash
# fm-revive-lib.sh - the one owner of the EXITED-AGENT signature and the in-place
# resume form for it.
#
# Why this exists: a crewmate's harness process can exit while the crewmate is
# idle - waiting out a long background no-mistakes round, for instance - leaving
# the endpoint alive at a shell prompt with the harness's own resume banner as the
# last thing it printed. Nothing else about that pane looks broken: the worktree,
# branch, commits, and validation run all survive, and the pane keeps existing, so
# every silence-based check (no new output, no status line, no turn-end) reads it
# exactly like a crewmate that is merely quiet. docs/crewmate-session-death.md
# records the two 2026-08-04 deaths that motivated this and the instrumentation
# added alongside it.
#
# The signature is deliberately two independent facts, both required:
#   1. the endpoint's foreground process is a plain shell, i.e. the backend's
#      recovery-grade agent state (bin/fm-backend.sh's fm_backend_agent_state) is
#      exactly `dead` - not `missing` (the endpoint itself is gone; there is
#      nothing to resume in place), and not `ambiguous`/`unreadable`/`unverified`;
#   2. the pane tail carries the harness's resume banner naming a session id.
# Either fact alone is too weak. A shell foreground process alone also describes a
# crewmate that shelled out; a banner alone also describes scrollback from an
# earlier exit that the crewmate has since been relaunched over. Requiring both,
# and treating anything less as not-exited, is what keeps a LIVE agent from ever
# being classified exited - the failure that would matter most, because reviving a
# live crewmate would put two agents on one validation run.
#
# The banner is also the only trustworthy source of the session id: it is the id
# the harness itself just wrote, not one firstmate guessed or cached.
#
# Callers must already have sourced bin/fm-backend.sh (endpoint reads) and, for
# the finished-worker test below, bin/fm-classify-lib.sh (status-line parsing).
# The launch-profile flag table is this library's own dependency and is sourced here.

# shellcheck source=bin/fm-launch-flags-lib.sh
. "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/fm-launch-flags-lib.sh"

# The literal the verified harnesses print on exit, immediately before the
# `<command> --resume <session-id>` form. Verified for grok (harness-adapters,
# grok 0.2.103) and observed for claude on 2026-08-04 (docs/crewmate-session-death.md).
FM_REVIVE_BANNER_MARKER='Resume this session with:'

# How many trailing pane lines the banner scan reads. The banner is the harness's
# last output before the shell prompt returns, so a short tail is enough and keeps
# the read cheap on every backend.
FM_REVIVE_CAPTURE_LINES=${FM_REVIVE_CAPTURE_LINES:-60}

# Harnesses whose exit banner AND in-place resume form are both recorded facts.
# A harness outside this set can still be reported as exited when its banner
# happens to match, but fm_revive_resume_command refuses to invent a resume form
# for it, so revival escalates instead of guessing.
fm_revive_supported_harness() {  # <harness>
  case "${1:-}" in
    claude|grok) return 0 ;;
    *) return 1 ;;
  esac
}

# fm_revive_parse_resume: read the resume banner out of captured pane text.
# Prints "<command-word> <session-id>" and returns 0 on a clean parse; returns 1
# when no banner line is present or it carries no `--resume <id>` token.
# The LAST banner in the capture wins: pane output is chronological, so a pane
# that was revived once already and died again shows the newest id last.
fm_revive_parse_resume() {  # <pane-text>
  local text=${1:-} line rest cmd id
  [ -n "$text" ] || return 1
  line=$(printf '%s\n' "$text" | grep -F "$FM_REVIVE_BANNER_MARKER" | tail -1)
  [ -n "$line" ] || return 1
  rest=${line#*"$FM_REVIVE_BANNER_MARKER"}
  rest=${rest#"${rest%%[![:space:]]*}"}
  cmd=${rest%%[[:space:]]*}
  cmd=${cmd##*/}
  case "$cmd" in
    ''|*[!A-Za-z0-9._-]*) return 1 ;;
  esac
  case "$rest" in
    *--resume[[:space:]]*) ;;
    *) return 1 ;;
  esac
  id=${rest#*--resume}
  id=${id#"${id%%[![:space:]]*}"}
  id=${id%%[[:space:]]*}
  # Trim a trailing terminal artifact (a box border, a quote) without accepting an
  # id that is not a plain session token.
  case "$id" in
    ''|*[!A-Za-z0-9._-]*) return 1 ;;
  esac
  printf '%s %s' "$cmd" "$id"
}

# fm_revive_exited_signature: the full two-fact test against a live endpoint.
# Prints "<command-word> <session-id>" and returns 0 ONLY when the endpoint is
# confidently agent-free AND shows the resume banner. Returns 1 in every other
# case, including every read failure, so an unreadable endpoint is never called
# exited.
fm_revive_exited_signature() {  # <backend> <target> [expected-label]
  local backend=$1 target=$2 label=${3:-} agent_state text
  [ -n "$backend" ] && [ -n "$target" ] || return 1
  agent_state=$(fm_backend_agent_state "$backend" "$target" 2>/dev/null) || return 1
  [ "$agent_state" = dead ] || return 1
  text=$(fm_backend_capture "$backend" "$target" "$FM_REVIVE_CAPTURE_LINES" "$label" 2>/dev/null) || return 1
  fm_revive_parse_resume "$text"
}

# fm_revive_resume_command: the in-place relaunch command for one exited session.
# It rebuilds the crewmate's original launch posture around `--resume <id>`: the
# same autonomy flag, the same env scoping, and the same recorded model/effort
# profile, so a revived crewmate is not silently demoted to harness defaults.
# <secondmate-domain> is 1 when this home is a secondmate home, matching
# fm-spawn.sh's claude-secondmate wrapper rule.
# Returns 1 for a harness with no recorded resume form rather than guessing one.
fm_revive_resume_command() {  # <harness> <session-id> <secondmate-domain> [model] [effort]
  local harness=$1 id=$2 sub=${3:-0} model=${4:-} effort=${5:-} flags claude_bin
  [ -n "$id" ] || return 1
  flags="$(fm_launch_model_flag "$harness" "$model")$(fm_launch_effort_flag "$harness" "$effort")"
  case "$harness" in
    claude)
      # Same env scoping as the spawn template: ghost-text suppression keeps the
      # composer readable, and the background-shell pressure reaper is the one
      # named reaper that can stop a crewmate's own background work.
      claude_bin=claude
      [ "$sub" = 1 ] && claude_bin=claude-secondmate
      printf '%s' "CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false CLAUDE_CODE_DISABLE_BG_SHELL_PRESSURE_REAP=1 $claude_bin --dangerously-skip-permissions ${flags}--resume $(fm_launch_shell_quote "$id")"
      ;;
    grok)
      printf '%s' "grok --always-approve ${flags}--resume $(fm_launch_shell_quote "$id")"
      ;;
    *)
      return 1
      ;;
  esac
}

# --- the finished-worker exclusion ------------------------------------------
#
# One shape wears the exited-agent signature without being a death: a crewmate
# that reported a result and then ended its own session. Resuming that would put
# a finished worker back onto finished work. The signature cannot see the
# difference, so this pair of facts decides it, and BOTH are required:
#   1. the last status line's verb is `done` or `failed`. Only those two report a
#      RESULT. `needs-decision` and `blocked` mean the crew is PARKED awaiting
#      firstmate, and a crew whose harness died while parked there is exactly the
#      case worth reviving;
#   2. state/<id>.agent-exit records a clean self-exit (`exit=0`) as its most
#      recent line. A status log alone is not proof: bin/fm-watch.sh documents
#      that a crew's log keeps showing a pre-validation `done:` leftover for the
#      whole duration of a validation round, which is the exact state both
#      2026-08-04 crews were in when they died.
# Every uncertainty leaves the task REVIVABLE - a signalled exit, an absent file
# (every task spawned before the instrumentation), an unreadable file, an
# unparseable line. An unnecessary revival is recoverable; a refused revival
# reproduces the original incident.
# bin/fm-revive.sh's refusal and bin/fm-watch.sh's wake wording both call this,
# so the script and the wake reason can never disagree about one crew.

# fm_revive_clean_self_exit: 0 when the task's most recent recorded agent exit is
# a clean 0. Anything else, including no record at all, returns 1.
fm_revive_clean_self_exit() {  # <state-dir> <id>
  local f=$1/$2.agent-exit line rc
  [ -f "$f" ] && [ -r "$f" ] || return 1
  line=$(grep -v '^[[:space:]]*$' "$f" 2>/dev/null | tail -1) || return 1
  [ -n "$line" ] || return 1
  case "$line" in
    *exit=*) ;;
    *) return 1 ;;
  esac
  rc=${line##*exit=}
  rc=${rc%%[[:space:]]*}
  [ "$rc" = 0 ]
}

# fm_revive_finished_worker: 0 when the task reported a result AND its agent then
# exited cleanly on its own, i.e. this is a finished worker rather than a death.
# Needs bin/fm-classify-lib.sh sourced for the status-line parsing it borrows.
fm_revive_finished_worker() {  # <state-dir> <id>
  local verb
  verb=$(status_line_verb "$(last_status_line "$1/$2.status")")
  case "$verb" in
    done|failed) ;;
    *) return 1 ;;
  esac
  fm_revive_clean_self_exit "$1" "$2"
}

# --- revival accounting -----------------------------------------------------
#
# state/<id>.revivals holds the number of in-place revivals attempted for a task.
# It is the durable answer to "has this already happened once?", which is what
# separates a recoverable one-off from a task that keeps killing its own session
# and therefore needs the captain rather than another silent retry.

# Default in-place revivals allowed per task. One: the first death is recoverable
# noise, a second death on the same task is a real blocker worth surfacing.
# Sanitized like every other numeric tunable here, because a non-numeric value
# would otherwise abort the budget comparison with an "integer expression
# expected" error that reads as the benign "nothing to revive" outcome.
FM_REVIVE_MAX=${FM_REVIVE_MAX:-1}
case "$FM_REVIVE_MAX" in ''|*[!0-9]*) FM_REVIVE_MAX=1 ;; esac

fm_revive_count() {  # <state-dir> <id>
  local n
  n=$(cat "$1/$2.revivals" 2>/dev/null || true)
  case "$n" in
    ''|*[!0-9]*) n=0 ;;
  esac
  printf '%s' "$n"
}

fm_revive_count_bump() {  # <state-dir> <id> -> prints the new count
  local n
  n=$(( $(fm_revive_count "$1" "$2") + 1 ))
  printf '%s\n' "$n" > "$1/$2.revivals" || return 1
  printf '%s' "$n"
}

# fm_revive_count_set: force the recorded count back to a known value. The budget
# is spent by the RELAUNCH, so a caller that bumped the counter and then could not
# type the relaunch at all must restore the prior count rather than charge a task
# for an attempt that never reached its endpoint. A count of 0 removes the file, so
# a never-revived task keeps no record.
fm_revive_count_set() {  # <state-dir> <id> <count>
  local n=${3:-}
  case "$n" in
    ''|*[!0-9]*) return 1 ;;
  esac
  if [ "$n" = 0 ]; then
    rm -f "$1/$2.revivals"
    return 0
  fi
  printf '%s\n' "$n" > "$1/$2.revivals"
}
