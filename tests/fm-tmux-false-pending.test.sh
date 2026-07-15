#!/usr/bin/env bash
# tests/fm-tmux-false-pending.test.sh - the OpenCode false "Enter swallowed" guard
# (bin/fm-tmux-lib.sh: fm_tmux_row_is_typed_text + the downgrade in
# fm_tmux_submit_enter_core).
#
# The bug this pins (reproduced live on a throwaway opencode, 2026-07-15): opencode
# keeps the composer INPUT on the left of the cursor row and right-aligns the cwd
# PATH on that SAME row. After a REAL submit the input is gone but the path remains,
# so the plain composer classifier still reads `pending` and fm-send wrongly reported
# "Enter swallowed / text not submitted" for a message that had in fact landed. This
# is stable, not a timing race.
#
# The fix reads the cursor row for the TAIL of the text we actually typed, and only
# then downgrades a false `pending` to `empty`. The contract is deliberately
# FAIL-CLOSED: it keeps `pending` unless our text is genuinely GONE, so a real
# swallow can never be reported as submitted. That direction matters most - the
# away-mode daemon shares this submit core, and a genuinely-swallowed escalation
# must still surface as pending.
#
# The literal-compare case below passes an unexpanded `$no-mistakes` in single
# quotes on purpose - the point is that a row may hold glob/regex/`$` bytes and the
# compare must stay literal - so SC2016 (which flags single-quoted `$` as a
# probably-forgotten expansion) is a false positive here, disabled file-wide exactly
# as tests/fm-send-popup-settle.test.sh does for the same reason.
# shellcheck disable=SC2016
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=bin/fm-composer-lib.sh
. "$ROOT/bin/fm-composer-lib.sh"
# shellcheck source=bin/fm-tmux-lib.sh
. "$ROOT/bin/fm-tmux-lib.sh"

# A fake tmux driven by two globals: FAKE_CURSOR_Y (what display-message reports)
# and FAKE_ROW (what capture-pane returns for that row). Every other subcommand is
# a no-op success, so the submit path runs without a real server.
FAKE_CURSOR_Y=5
FAKE_ROW=''
tmux() {
  case "${1:-}" in
    display-message) printf '%s' "$FAKE_CURSOR_Y" ;;
    capture-pane)    printf '%s\n' "$FAKE_ROW" ;;
    *)               return 0 ;;
  esac
}
sleep() { :; }

# The real-world row: opencode's right-aligned cwd path sharing the composer row.
OC_PATH_ROW='                                        ~/Code/secondmate/projects/comfyui'

# --- fm_tmux_row_is_typed_text: the needle -----------------------------------

test_row_still_showing_our_text_stays_pending() {
  FAKE_ROW="❯ please rebase onto main${OC_PATH_ROW}"
  fm_tmux_row_is_typed_text fake:win 'please rebase onto main' \
    || fail 'text still on the cursor row must read as typed (keep pending) - a REAL swallow'
  pass 'fm_tmux_row_is_typed_text: our text still on the row reads typed, so pending stands'
}

test_our_text_gone_but_path_remains_is_not_typed_text() {
  # THE REGRESSION: a real submit clears the input; opencode's cwd path stays on the
  # same row, which the plain classifier calls `pending`. Our text is gone, so this
  # must NOT read as typed - that is what lets the caller downgrade the false verdict.
  FAKE_ROW="$OC_PATH_ROW"
  ! fm_tmux_row_is_typed_text fake:win 'please rebase onto main' \
    || fail 'a row holding only opencode cwd path must NOT read as our typed text (false pending)'
  pass 'fm_tmux_row_is_typed_text: opencode cwd path alone is not our text, so a false pending can downgrade'
}

test_long_text_matches_on_its_tail() {
  # The cursor sits at the END of what we typed, so only the TAIL is a reliable
  # needle (the message may have wrapped). The helper compares the last 24 chars.
  local long='a very long steer that certainly wrapped across several composer rows ending HERE'
  FAKE_ROW="wrapped remnant ...composer rows ending HERE"
  fm_tmux_row_is_typed_text fake:win "$long" \
    || fail 'long text must match on its 24-char tail, since the cursor sits at the end'
  pass 'fm_tmux_row_is_typed_text: long text is matched by its tail, not its head'
}

test_literal_compare_survives_glob_and_regex_bytes() {
  # The row may hold glob/regex bytes; the compare is grep -qF for exactly this.
  FAKE_ROW='❯ run $no-mistakes [a-z]* (now)'
  fm_tmux_row_is_typed_text fake:win 'run $no-mistakes [a-z]* (now)' \
    || fail 'compare must be literal - glob/regex bytes in the row must not break matching'
  pass 'fm_tmux_row_is_typed_text: comparison is literal, so glob/regex bytes match safely'
}

# --- fail-closed: never call a real swallow "submitted" ----------------------

test_empty_text_is_fail_closed() {
  FAKE_ROW="$OC_PATH_ROW"
  ! fm_tmux_row_is_typed_text fake:win '' \
    || fail 'empty text must return false rather than assert anything about the row'
  pass 'fm_tmux_row_is_typed_text: empty text returns false (nothing to look for)'
}

test_unreadable_cursor_row_keeps_pending() {
  # If cursor_y is not a number, or the row is empty, we cannot prove the text left.
  # Fail-closed means: do not claim it is gone.
  local saved=$FAKE_CURSOR_Y
  FAKE_CURSOR_Y='not-a-number'; FAKE_ROW='whatever'
  ! fm_tmux_row_is_typed_text fake:win 'some text' \
    || fail 'a non-numeric cursor_y must not be treated as proof our text is gone'
  FAKE_CURSOR_Y=$saved; FAKE_ROW=''
  ! fm_tmux_row_is_typed_text fake:win 'some text' \
    || fail 'an empty captured row must not be treated as proof our text is gone'
  pass 'fm_tmux_row_is_typed_text: unreadable cursor row / empty capture stay fail-closed'
}

# --- the caller: the downgrade only fires when the text truly left ------------

test_submit_core_downgrades_false_pending_to_empty() {
  # Composer classifier says `pending` (the path is on the row) but our text is gone
  # -> the message really submitted. Must report `empty`, NOT `pending`.
  FAKE_ROW="$OC_PATH_ROW"
  local out
  out=$(fm_tmux_submit_enter_core fake:win 2 0 'please rebase onto main')
  [ "$out" = empty ] \
    || fail "a false pending (our text gone, only cwd path left) must downgrade to empty, got '$out'"
  pass 'fm_tmux_submit_enter_core: a false pending downgrades to empty - the end of the bogus "Enter swallowed"'
}

test_submit_core_reports_a_genuine_swallow_as_pending() {
  # THE DIRECTION THAT MATTERS MOST. Our text is STILL on the row: the Enter really
  # was swallowed. No downgrade may happen, or the away-mode daemon would believe a
  # dropped escalation had been delivered.
  FAKE_ROW="❯ please rebase onto main${OC_PATH_ROW}"
  local out
  out=$(fm_tmux_submit_enter_core fake:win 2 0 'please rebase onto main')
  [ "$out" = pending ] \
    || fail "a GENUINE swallow (our text still on the row) must stay pending, got '$out'"
  pass 'fm_tmux_submit_enter_core: a genuine swallow still reports pending - the fix cannot mask a real drop'
}

test_submit_core_without_text_cannot_downgrade() {
  # No text passed -> no needle -> the guard must not fire at all.
  FAKE_ROW="❯ leftover typing"
  local out
  out=$(fm_tmux_submit_enter_core fake:win 2 0)
  [ "$out" = pending ] \
    || fail "with no text to look for, a pending verdict must stand, got '$out'"
  pass 'fm_tmux_submit_enter_core: with no typed text the downgrade never fires'
}

test_row_still_showing_our_text_stays_pending
test_our_text_gone_but_path_remains_is_not_typed_text
test_long_text_matches_on_its_tail
test_literal_compare_survives_glob_and_regex_bytes
test_empty_text_is_fail_closed
test_unreadable_cursor_row_keeps_pending
test_submit_core_downgrades_false_pending_to_empty
test_submit_core_reports_a_genuine_swallow_as_pending
test_submit_core_without_text_cannot_downgrade
