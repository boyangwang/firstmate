#!/usr/bin/env bash
# fm-agent-exit.sh <target> [--harness <name>]
#
# Exit the agent running in <target> RELIABLY and harness-aware, then VERIFY it
# actually stopped. This is the scripted, popup-beating replacement for the
# hand-rolled `tmux send-keys -t <window> '/exit' Enter` firstmate used to type
# by hand during a wedged-crewmate exit or a secondmate restart.
#
# Why this exists: typing a slash exit command (`/exit`, `/quit`) opens the
# harness's slash-autocomplete popup, and the FIRST Enter selects the popup entry
# instead of submitting, so the command sits unsubmitted in the composer and the
# agent stays up - forcing a human to hand-send a second Enter on EVERY exit. The
# send path already solved this: fm_tmux_submit_core (bin/fm-tmux-lib.sh) types
# once then RETRIES Enter, reading the real composer row until it clears, so it
# beats the same popup. fm-send cannot be reused directly for the exit because it
# prepends the from-firstmate marker for a kind=secondmate target, which would
# corrupt a leading slash command. This helper reuses the proven submit core with
# NO marker instead.
#
# Target resolution mirrors fm-send.sh: a task/secondmate selector (an exact task
# id or a legacy `fm-<id>` label) resolves through this home's state/<id>.meta for
# both the recorded backend target (`window=`) and the `harness=` field; an
# explicit `session:window` target is accepted too and, when it does not match
# recorded meta, is treated as tmux with the harness supplied via --harness.
# --harness always overrides the resolved harness.
#
# Harness exit commands (verified set, see the harness-adapters skill):
#   claude, opencode -> /exit    (slash-submit through fm_tmux_submit_core)
#   codex, pi        -> /quit    (slash-submit through fm_tmux_submit_core)
#   grok             -> Ctrl+Q double-press within 1000ms (NOT a slash command;
#                                send the key twice, no text)
#
# Verification: after dispatching the exit, poll the tmux pane until its live
# foreground process is confidently back to a bare shell (fm_backend_agent_alive
# == dead) or the pane is gone. Success is reported on stdout with exit status 0;
# a still-running agent after the bounded wait fails LOUDLY on stderr with exit
# status 1, so a caller (and firstmate) can trust the exit landed rather than
# silently leaving the agent up.
#
# Backend scope: tmux only. A task whose meta records a non-tmux backend is out
# of scope here and is refused explicitly rather than mishandled - the retried
# slash-submit and the shell-return verification are the tmux adapter's
# primitives (bin/fm-tmux-lib.sh, bin/backends/tmux.sh).
#
# Tunables: FM_EXIT_RETRIES (default 3) / FM_EXIT_SLEEP (0.4) / FM_EXIT_SETTLE
# (1.2) shape the slash-submit retry (mirroring fm-send's FM_SEND_* defaults);
# FM_EXIT_ATTEMPTS (default 20) / FM_EXIT_POLL (0.5) bound the exit verification
# (default ~10s).
set -eu

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# shellcheck source=bin/fm-gate-refuse-lib.sh
. "$SCRIPT_DIR/fm-gate-refuse-lib.sh"
# Fail closed before any fleet mutation: a no-mistakes gate agent must never exit
# a crewmate (same boundary fm-send enforces; see bin/fm-gate-refuse-lib.sh).
fm_refuse_if_gate_agent

if [ -z "${FM_HOME+x}" ] || [ -z "${FM_HOME:-}" ]; then
  echo "error: FM_HOME is not set; fm-agent-exit refuses to resolve targets without an explicit firstmate home" >&2
  exit 1
fi

STATE="${FM_STATE_OVERRIDE:-$FM_HOME/state}"
if [ ! -d "$FM_HOME" ]; then
  echo "error: FM_HOME '$FM_HOME' is not a directory; fm-agent-exit cannot resolve this home's state" >&2
  exit 1
fi
if [ ! -d "$STATE" ]; then
  echo "error: state dir '$STATE' is missing; fm-agent-exit cannot resolve targets for FM_HOME '$FM_HOME'" >&2
  exit 1
fi

# shellcheck source=bin/fm-backend.sh
. "$SCRIPT_DIR/fm-backend.sh"

usage() {
  echo "usage: fm-agent-exit.sh <target> [--harness <name>]" >&2
}

RAW_TARGET=""
HARNESS_OVERRIDE=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --harness)
      [ "$#" -ge 2 ] || { echo "error: --harness needs a value" >&2; usage; exit 1; }
      HARNESS_OVERRIDE=$2
      shift 2
      ;;
    --harness=*)
      HARNESS_OVERRIDE=${1#--harness=}
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    --)
      shift
      ;;
    -*)
      echo "error: unknown option '$1'" >&2
      usage
      exit 1
      ;;
    *)
      if [ -z "$RAW_TARGET" ]; then
        RAW_TARGET=$1
        shift
      else
        echo "error: unexpected extra argument '$1'" >&2
        usage
        exit 1
      fi
      ;;
  esac
done

if [ -z "$RAW_TARGET" ]; then
  echo "error: no target given" >&2
  usage
  exit 1
fi

# Resolve the backend target, backend, and harness the same way fm-send does:
# a task/secondmate selector routes through this home's meta; an explicit
# session:window target with no meta is treated as tmux.
RESOLVED_TARGET=""
TARGET_BACKEND=""
TARGET_HARNESS=""

meta=$(fm_backend_meta_for_selector "$RAW_TARGET" "$STATE" 2>/dev/null || true)
if [ -z "$meta" ]; then
  case "$RAW_TARGET" in
    *:*) meta=$(fm_backend_meta_for_window "$RAW_TARGET" "$STATE" 2>/dev/null || true) ;;
  esac
fi

if [ -n "$meta" ]; then
  RESOLVED_TARGET=$(fm_backend_target_of_meta "$meta")
  if [ -z "$RESOLVED_TARGET" ]; then
    echo "error: no backend target recorded in $meta" >&2
    exit 1
  fi
  TARGET_BACKEND=$(fm_backend_of_meta "$meta")
  TARGET_HARNESS=$(fm_meta_get "$meta" harness)
else
  case "$RAW_TARGET" in
    *:*)
      RESOLVED_TARGET=$RAW_TARGET
      TARGET_BACKEND=tmux
      ;;
    *)
      echo "error: target '$RAW_TARGET' is not resolvable (no meta in $STATE). Use an exact task id, fm-<id>, or an explicit session:window with --harness." >&2
      exit 1
      ;;
  esac
fi

# --harness overrides whatever meta recorded (and supplies it for a bare
# explicit target that carries none).
[ -n "$HARNESS_OVERRIDE" ] && TARGET_HARNESS=$HARNESS_OVERRIDE

if [ -z "$TARGET_HARNESS" ]; then
  echo "error: harness for '$RAW_TARGET' is unknown; pass --harness <name> (verified: claude codex opencode pi grok)" >&2
  exit 1
fi

# tmux-only. A non-tmux backend target is out of scope for this helper: its
# retried slash-submit and shell-return verification are tmux primitives.
if [ "$TARGET_BACKEND" != tmux ]; then
  echo "error: backend '$TARGET_BACKEND' is out of scope for fm-agent-exit (tmux only); exit '$RAW_TARGET' through its own backend adapter" >&2
  exit 1
fi

fm_backend_source tmux >/dev/null 2>&1 || { echo "error: could not load the tmux backend adapter" >&2; exit 1; }

# fm_agent_exit_dispatch: send the harness-specific exit command to <target>.
# Slash-command harnesses go through fm_tmux_submit_core (the proven retried-Enter
# path that beats the slash-autocomplete popup), with NO from-firstmate marker.
# grok is exited with a double Ctrl+Q within 1000ms, not a slash command.
fm_agent_exit_dispatch() {  # <harness> <target>
  local harness=$1 target=$2 cmd retries sleep_s settle verdict
  retries=${FM_EXIT_RETRIES:-3}
  sleep_s=${FM_EXIT_SLEEP:-0.4}
  settle=${FM_EXIT_SETTLE:-1.2}
  case "$harness" in
    claude|opencode) cmd='/exit' ;;
    codex|pi)        cmd='/quit' ;;
    grok)
      # Double Ctrl+Q within 1000ms; no text, no submit. The confirm press must
      # land inside grok's 1000ms window, so keep the gap well under a second.
      fm_backend_tmux_send_key "$target" C-q || { echo "error: could not send Ctrl+Q to $target" >&2; return 1; }
      sleep 0.2
      fm_backend_tmux_send_key "$target" C-q || { echo "error: could not send the confirming Ctrl+Q to $target" >&2; return 1; }
      return 0
      ;;
    *)
      echo "error: unverified harness '$harness'; cannot exit '$target' (verified: claude codex opencode pi grok)" >&2
      return 1
      ;;
  esac
  # Slash exit: type once, then submit with retried Enter, reading the composer
  # until it clears so a popup-swallowed first Enter is retried, not lost. A
  # `pending` verdict means the submit never landed; anything else (empty, or the
  # bare shell the agent left behind reading `unknown`) means it went through.
  verdict=$(fm_tmux_submit_core "$target" "$cmd" "$retries" "$sleep_s" "$settle")
  case "$verdict" in
    pending)
      echo "error: exit command '$cmd' was not submitted to $target (Enter swallowed; left in composer)" >&2
      return 1
      ;;
    send-failed)
      echo "error: could not type exit command '$cmd' into $target" >&2
      return 1
      ;;
  esac
  return 0
}

# fm_agent_exit_verify: poll <target> until its agent is confidently gone - the
# pane vanished, or its live foreground process is back to a bare shell
# (fm_backend_agent_alive == dead). Bounded by FM_EXIT_ATTEMPTS polls spaced
# FM_EXIT_POLL apart. Returns 0 once confirmed, 1 on timeout.
fm_agent_exit_verify() {  # <target>
  local target=$1 attempts poll i=0 alive
  attempts=${FM_EXIT_ATTEMPTS:-20}
  poll=${FM_EXIT_POLL:-0.5}
  while [ "$i" -lt "$attempts" ]; do
    if ! fm_backend_target_exists tmux "$target"; then
      return 0
    fi
    alive=$(fm_backend_agent_alive tmux "$target")
    [ "$alive" = dead ] && return 0
    sleep "$poll"
    i=$((i + 1))
  done
  return 1
}

if ! fm_agent_exit_dispatch "$TARGET_HARNESS" "$RESOLVED_TARGET"; then
  echo "error: failed to send the $TARGET_HARNESS exit command to $RAW_TARGET ($RESOLVED_TARGET)" >&2
  exit 1
fi

if fm_agent_exit_verify "$RESOLVED_TARGET"; then
  echo "exited: $RAW_TARGET ($TARGET_HARNESS) agent stopped at $RESOLVED_TARGET"
  exit 0
fi

echo "error: $RAW_TARGET ($TARGET_HARNESS) did not exit: the agent at $RESOLVED_TARGET is still running after the bounded wait" >&2
exit 1
