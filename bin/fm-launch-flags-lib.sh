#!/usr/bin/env bash
# fm-launch-flags-lib.sh - the one owner of harness launch-profile flag rendering.
#
# Two callers need the same table: bin/fm-spawn.sh, which builds a first launch,
# and bin/fm-revive.sh, which rebuilds the same profile around a `--resume` of an
# exited session. Keeping the table here means a verified flag change lands once
# instead of drifting between a spawn copy and a revive copy.
#
# The verified per-harness flags and their evidence live in the harness-adapters
# skill's launch-profile-axes table; the rule below is only its mechanical form.
# An axis a harness's installed CLI was never verified to accept is OMITTED, never
# guessed: fm-spawn still records the requested value in state/<id>.meta so the
# request is visible, but the launch itself stays valid.
#
# Each renderer prints a trailing space when it emits anything and prints nothing
# at all when the axis is empty, `default`, or unsupported, so a caller can
# concatenate the two directly into a command string.

# fm_launch_shell_quote: single-quote <text> for safe interpolation into a command
# line typed into the target pane's shell.
fm_launch_shell_quote() {  # <text>
  printf "'"
  printf '%s' "$1" | sed "s/'/'\\\\''/g"
  printf "'"
}

# fm_launch_exit_capture_clause: the agent-exit instrumentation suffix, appended
# to a launch command so the pane shell records how that agent process ended.
# Harness-agnostic, because it wraps the pane shell's own view of the launch
# rather than anything the harness does: when the agent ends for ANY reason, the
# shell appends one timestamped line with its exit status to
# state/<id>.agent-exit. That line is what distinguishes a clean self-exit (0)
# from something signalling the process (143 = SIGTERM, 137 = SIGKILL) - the
# exact question two 2026-08-04 crewmate deaths could not answer, because nothing
# recorded the status at all and the OS kept no record either
# (docs/crewmate-session-death.md).
#
# Both launch paths append it through here, and neither may grow its own copy: a
# SPAWN records the first session's exit and a REVIVE records the resumed
# session's, so the file's most recent line always describes the session that is
# actually running. fm_revive_finished_worker reads that line as current
# evidence, so a revival that skipped the clause would leave the guard reading
# the dead session's status forever.
#
# The status is captured into a variable on the very next command: $? must be
# read before the timestamp's own command substitution overwrites it, or the
# clause would record date's exit status instead of the agent's.
fm_launch_exit_capture_clause() {  # <agent-exit-path>
  local path=${1:-}
  [ -n "$path" ] || return 1
  printf '%s' "; fm_rc=\$?; printf '%s exit=%s\\n' \"\$(date -u +%Y-%m-%dT%H:%M:%SZ)\" \"\$fm_rc\" >> $(fm_launch_shell_quote "$path")"
}

fm_launch_model_flag() {  # <harness> <model>
  local harness=$1 model=$2
  [ -n "$model" ] && [ "$model" != default ] || return 0
  case "$harness" in
    claude|codex|opencode|pi|grok)
      printf -- '--model %s ' "$(fm_launch_shell_quote "$model")"
      ;;
  esac
}

fm_launch_effort_flag() {  # <harness> <effort>
  local harness=$1 effort=$2
  [ -n "$effort" ] && [ "$effort" != default ] || return 0
  case "$harness" in
    claude)
      case "$effort" in
        low|medium|high|xhigh|max) printf -- '--effort %s ' "$(fm_launch_shell_quote "$effort")" ;;
      esac
      ;;
    codex)
      # The installed codex config schema uses model_reasoning_effort, and the
      # bundled model catalog advertises low|medium|high|xhigh. Omit max rather
      # than passing an unsupported value.
      case "$effort" in
        low|medium|high|xhigh) printf -- '-c %s ' "$(fm_launch_shell_quote "model_reasoning_effort=\"$effort\"")" ;;
      esac
      ;;
    grok)
      # grok exposes both --effort and --reasoning-effort; firstmate's profile
      # axis is the reasoning knob. As of grok 0.2.99, --reasoning-effort accepts
      # only low|medium|high and rejects both xhigh and max, so omit those rather
      # than passing a known-bad value.
      case "$effort" in
        low|medium|high) printf -- '--reasoning-effort %s ' "$(fm_launch_shell_quote "$effort")" ;;
      esac
      ;;
    pi)
      # Pi 0.80.6 accepts the full shared effort vocabulary, including max, through
      # its --thinking flag.
      case "$effort" in
        low|medium|high|xhigh|max) printf -- '--thinking %s ' "$(fm_launch_shell_quote "$effort")" ;;
      esac
      ;;
    # opencode's interactive `opencode --prompt` launch has a verified --model
    # flag but no verified effort flag. Its `opencode run --variant` flag belongs
    # to a different, non-interactive launch mode, so firstmate does not pass it.
  esac
}
