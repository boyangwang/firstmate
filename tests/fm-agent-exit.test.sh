#!/usr/bin/env bash
# fm-agent-exit.sh - reliable, popup-beating, verified agent exit.
#
# The bug this proves out: typing a slash exit command (`/exit`, `/quit`) opens
# the harness's slash-autocomplete popup, and the FIRST Enter selects the popup
# entry instead of submitting, so the command sits UNSUBMITTED in the composer
# and the agent stays up. A raw single `send-keys ... '/exit' Enter` therefore
# leaves the agent running (RED); fm-agent-exit reuses fm_tmux_submit_core's
# retried Enter to land the exit (GREEN), exactly as fm-send already does for the
# send path.
#
# All cases run against a stateful fake tmux (no real terminal, no real agent)
# that mimics the popup eating the first Enter: it holds a composer buffer, and
# an Enter only "lands" (clears the buffer, exits the agent) once more than
# FAKE_TMUX_SWALLOW Enters have arrived since the text was typed. It also tracks
# the pane's foreground command (the harness while up, a bare shell once exited)
# so fm-agent-exit's shell-return verification has something real to read. `sleep`
# is stubbed to a no-op so the retry and verification loops run instantly.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

EXIT_BIN="$ROOT/bin/fm-agent-exit.sh"

TMP_ROOT=$(fm_test_tmproot fm-agent-exit)

# make_stubs <dir> <harness>: build a fakebin with the stateful fake tmux and a
# no-op sleep. The fake tmux keeps its state under <dir>/tmuxstate so a test can
# inspect the composer/exit/keypress ledger after driving it.
make_stubs() {  # <dir> <harness> -> echoes fakebin dir
  local dir=$1 harness=$2 fb="$1/fakebin" st="$1/tmuxstate"
  mkdir -p "$fb" "$st"
  : > "$st/composer"
  printf '0\n' > "$st/enter_count"
  printf '0\n' > "$st/ctrlq_count"
  printf '0\n' > "$st/exited"
  printf '%s\n' "$harness" > "$st/harness"
  {
    printf '#!/usr/bin/env bash\n'
    printf '# Stateful fake tmux: models a slash-autocomplete popup swallowing the first\n'
    printf '# Enter. State dir is baked in so the child inherits nothing but SWALLOW/NO_EXIT.\n'
    printf 'set -u\n'
    printf 'st=%q\n' "$st"
    cat <<'SH'
cmd=${1:-}; shift || true
case "$cmd" in
  send-keys)
    target=""; mode=""; payload=""
    while [ "$#" -gt 0 ]; do
      case "$1" in
        -t) target=${2:-}; shift 2 ;;
        -l) mode=literal; payload=${2:-}; shift 2 ;;
        *)  mode=key; payload=$1; shift ;;
      esac
    done
    case "$mode" in
      literal)
        # Type text once; a fresh line resets the Enter counter.
        printf '%s' "$payload" > "$st/composer"
        printf '0\n' > "$st/enter_count"
        ;;
      key)
        case "$payload" in
          Enter)
            c=$(cat "$st/enter_count" 2>/dev/null || echo 0); c=$((c + 1))
            printf '%s\n' "$c" > "$st/enter_count"
            comp=$(cat "$st/composer" 2>/dev/null || printf '')
            if [ -n "$comp" ] && [ "$c" -gt "${FAKE_TMUX_SWALLOW:-1}" ]; then
              : > "$st/composer"                 # submit finally lands
              [ "${FAKE_TMUX_NO_EXIT:-0}" = 1 ] || printf '1\n' > "$st/exited"
            fi
            ;;
          C-q)
            c=$(cat "$st/ctrlq_count" 2>/dev/null || echo 0); c=$((c + 1))
            printf '%s\n' "$c" > "$st/ctrlq_count"
            [ "$c" -ge 2 ] && printf '1\n' > "$st/exited"
            ;;
        esac
        ;;
    esac
    exit 0
    ;;
  display-message)
    fmt=""
    for a in "$@"; do
      case "$a" in \#*) fmt=$a ;; esac
    done
    case "$fmt" in
      *cursor_y*) printf '5\n' ;;
      *pane_current_command*)
        if [ "$(cat "$st/exited" 2>/dev/null || echo 0)" = 1 ]; then
          printf 'zsh\n'
        else
          cat "$st/harness"
        fi
        ;;
      *) printf '%%1\n' ;;   # pane_id / anything else: pane still exists
    esac
    exit 0
    ;;
  capture-pane)
    comp=$(cat "$st/composer" 2>/dev/null || printf '')
    printf '\xe2\x94\x82 %s \xe2\x94\x82\n' "$comp"
    exit 0
    ;;
esac
exit 0
SH
  } > "$fb/tmux"
  chmod +x "$fb/tmux"
  cat > "$fb/sleep" <<'SH'
#!/usr/bin/env bash
exit 0
SH
  chmod +x "$fb/sleep"
  printf '%s\n' "$fb"
}

# new_case <harness>: fresh home with meta recording window=sess:win harness=...
# Echoes "<home> <fakebin> <tmuxstate>".
new_case() {  # <harness>
  local harness=$1 dir fb
  dir="$TMP_ROOT/case-$RANDOM-$RANDOM"; mkdir -p "$dir/state"
  fb=$(make_stubs "$dir" "$harness")
  fm_write_meta "$dir/state/exitcase.meta" "window=sess:win" "harness=$harness"
  printf '%s %s %s\n' "$dir" "$fb" "$dir/tmuxstate"
}

run_exit() {  # <home> <fakebin> <target> [extra-env...] -> sets RC/OUT
  local home=$1 fb=$2 target=$3; shift 3
  OUT=$(env "$@" PATH="$fb:$PATH" FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
    FM_EXIT_ATTEMPTS=4 FM_EXIT_POLL=0 \
    "$EXIT_BIN" "$target" 2>"$home/err"); RC=$?
  ERR=$(cat "$home/err" 2>/dev/null || printf '')
}

# --- RED: the raw single-Enter path leaves the exit UNSUBMITTED ---------------
#
# Drive the fake tmux with exactly what firstmate used to hand-type - one literal
# `/exit`, then a single Enter - and show the popup swallowed it: the composer
# still holds `/exit` and the agent never exited.
red_case=$(new_case claude)
red_fb=$(printf '%s' "$red_case" | cut -d' ' -f2)
red_st=$(printf '%s' "$red_case" | cut -d' ' -f3)
env FAKE_TMUX_STATE="$red_st" PATH="$red_fb:$PATH" tmux send-keys -t sess:win -l '/exit'
env FAKE_TMUX_STATE="$red_st" PATH="$red_fb:$PATH" tmux send-keys -t sess:win Enter
red_comp=$(cat "$red_st/composer" 2>/dev/null || printf '')
red_exited=$(cat "$red_st/exited" 2>/dev/null || echo 0)
if [ "$red_comp" = '/exit' ] && [ "$red_exited" = 0 ]; then
  pass "RED: raw single Enter leaves '/exit' unsubmitted, agent still up (composer='$red_comp')"
else
  fail "RED expected composer='/exit' and exited=0, got composer='$red_comp' exited='$red_exited'"
fi

# --- GREEN: fm-agent-exit's retried submit lands the exit ---------------------
green_case=$(new_case claude)
green_home=$(printf '%s' "$green_case" | cut -d' ' -f1)
green_fb=$(printf '%s' "$green_case" | cut -d' ' -f2)
green_st=$(printf '%s' "$green_case" | cut -d' ' -f3)
run_exit "$green_home" "$green_fb" exitcase FAKE_TMUX_SWALLOW=1
expect_code 0 "$RC" "GREEN: fm-agent-exit succeeds against a first-Enter-swallowing popup"
green_comp=$(cat "$green_st/composer" 2>/dev/null || printf '')
green_exited=$(cat "$green_st/exited" 2>/dev/null || echo 0)
[ -z "$green_comp" ] || fail "GREEN: composer should be cleared, still holds '$green_comp'"
[ "$green_exited" = 1 ] || fail "GREEN: agent should have exited, exited='$green_exited'"
case "$OUT" in
  exited:*) pass "GREEN: retried Enter submitted '/exit', agent exited, helper reported success" ;;
  *) fail "GREEN: expected an 'exited:' report, got '$OUT'" ;;
esac

# --- Harness dispatch: a slash-exit harness routes through the retry submit ----
# codex uses /quit; the same popup-swallow-then-retry must land it.
codex_case=$(new_case codex)
codex_home=$(printf '%s' "$codex_case" | cut -d' ' -f1)
codex_fb=$(printf '%s' "$codex_case" | cut -d' ' -f2)
codex_st=$(printf '%s' "$codex_case" | cut -d' ' -f3)
run_exit "$codex_home" "$codex_fb" exitcase FAKE_TMUX_SWALLOW=1
expect_code 0 "$RC" "codex /quit: fm-agent-exit succeeds"
[ "$(cat "$codex_st/exited")" = 1 ] || fail "codex: agent should have exited"
[ "$(cat "$codex_st/ctrlq_count")" = 0 ] || fail "codex: must NOT use Ctrl+Q (slash harness)"
pass "dispatch: codex routes through the retried slash submit, not Ctrl+Q"

# --- Harness dispatch: grok routes through double Ctrl+Q, not a slash ----------
grok_case=$(new_case grok)
grok_home=$(printf '%s' "$grok_case" | cut -d' ' -f1)
grok_fb=$(printf '%s' "$grok_case" | cut -d' ' -f2)
grok_st=$(printf '%s' "$grok_case" | cut -d' ' -f3)
run_exit "$grok_home" "$grok_fb" exitcase
expect_code 0 "$RC" "grok Ctrl+Q: fm-agent-exit succeeds"
[ "$(cat "$grok_st/ctrlq_count")" = 2 ] || fail "grok: expected a double Ctrl+Q, got $(cat "$grok_st/ctrlq_count")"
[ "$(cat "$grok_st/enter_count")" = 0 ] || fail "grok: must NOT type/submit a slash command"
[ -z "$(cat "$grok_st/composer")" ] || fail "grok: no text should be typed into the composer"
[ "$(cat "$grok_st/exited")" = 1 ] || fail "grok: agent should have exited after the double Ctrl+Q"
pass "dispatch: grok routes through double Ctrl+Q with no slash command"

# --- Verification: reports FAILURE when the agent does NOT exit ----------------
# The submit lands (composer clears) but the agent ignores it and stays up
# (FAKE_TMUX_NO_EXIT=1). fm-agent-exit must NOT falsely report success.
noexit_case=$(new_case claude)
noexit_home=$(printf '%s' "$noexit_case" | cut -d' ' -f1)
noexit_fb=$(printf '%s' "$noexit_case" | cut -d' ' -f2)
run_exit "$noexit_home" "$noexit_fb" exitcase FAKE_TMUX_SWALLOW=1 FAKE_TMUX_NO_EXIT=1
[ "$RC" -ne 0 ] || fail "verify: helper must FAIL when the agent stays up, got rc=$RC out='$OUT'"
case "$ERR" in
  *"did not exit"*) pass "verify: a still-running agent is reported as failure, not silently accepted" ;;
  *) fail "verify: expected a 'did not exit' failure on stderr, got '$ERR'" ;;
esac

# --- Verification: reports SUCCESS when the agent exits ------------------------
# (covered by GREEN above, asserted here as the explicit positive of the pair)
ok_case=$(new_case claude)
ok_home=$(printf '%s' "$ok_case" | cut -d' ' -f1)
ok_fb=$(printf '%s' "$ok_case" | cut -d' ' -f2)
run_exit "$ok_home" "$ok_fb" exitcase FAKE_TMUX_SWALLOW=1
expect_code 0 "$RC" "verify: a genuinely exited agent is reported as success"
pass "verify: success is reported only after the agent actually stops"

# --- Guard: a non-tmux backend target is refused explicitly -------------------
nb_dir="$TMP_ROOT/nonbackend-$RANDOM"; mkdir -p "$nb_dir/state"
nb_fb=$(make_stubs "$nb_dir" claude)
fm_write_meta "$nb_dir/state/exitcase.meta" "backend=herdr" "window=sess:pane" "harness=claude"
OUT=$(env PATH="$nb_fb:$PATH" FM_HOME="$nb_dir" FM_STATE_OVERRIDE="$nb_dir/state" \
  "$EXIT_BIN" exitcase 2>"$nb_dir/err"); RC=$?
ERR=$(cat "$nb_dir/err")
[ "$RC" -ne 0 ] || fail "guard: a non-tmux backend must be refused, got rc=$RC"
case "$ERR" in
  *"out of scope"*) pass "guard: a non-tmux backend target is refused explicitly, not mishandled" ;;
  *) fail "guard: expected an 'out of scope' refusal, got '$ERR'" ;;
esac

# --- Guard: an unknown harness (no meta, no --harness) is refused -------------
uh_dir="$TMP_ROOT/unknownharness-$RANDOM"; mkdir -p "$uh_dir/state"
uh_fb=$(make_stubs "$uh_dir" claude)
OUT=$(env PATH="$uh_fb:$PATH" FM_HOME="$uh_dir" FM_STATE_OVERRIDE="$uh_dir/state" \
  "$EXIT_BIN" sess:win 2>"$uh_dir/err"); RC=$?
ERR=$(cat "$uh_dir/err")
[ "$RC" -ne 0 ] || fail "guard: an explicit target with no harness must be refused"
case "$ERR" in
  *"harness"*"unknown"*) pass "guard: an explicit target with no resolvable harness is refused" ;;
  *) fail "guard: expected an unknown-harness refusal, got '$ERR'" ;;
esac

# --- Explicit session:window target with --harness resolves and exits ----------
ex_dir="$TMP_ROOT/explicit-$RANDOM"; mkdir -p "$ex_dir/state"
ex_fb=$(make_stubs "$ex_dir" claude)
ex_st="$ex_dir/tmuxstate"
OUT=$(env FAKE_TMUX_SWALLOW=1 PATH="$ex_fb:$PATH" FM_HOME="$ex_dir" FM_STATE_OVERRIDE="$ex_dir/state" \
  FM_EXIT_ATTEMPTS=4 FM_EXIT_POLL=0 \
  "$EXIT_BIN" sess:win --harness claude 2>"$ex_dir/err"); RC=$?
expect_code 0 "$RC" "explicit target + --harness: fm-agent-exit succeeds"
[ "$(cat "$ex_st/exited")" = 1 ] || fail "explicit target: agent should have exited"
pass "explicit session:window with --harness resolves as tmux and exits reliably"

pass "fm-agent-exit: all cases"
