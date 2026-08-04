#!/usr/bin/env bash
# Behavior tests for the exited-agent signature (bin/fm-revive-lib.sh) and the
# in-place revival it drives (bin/fm-revive.sh).
#
# The hazard this whole feature has to respect is asymmetric. Missing an exited
# agent costs minutes of dead air; MIS-classifying a live agent as exited would
# type a `--resume` into a working crewmate and put two agents on one validation
# run. So the cases below spend most of their weight on the negative direction:
#   (a) a shell prompt showing the resume banner is exited, id parsed exactly;
#   (b) a BUSY agent pane is never exited, even with the banner in its scrollback;
#   (c) an idle-but-alive agent pane is never exited (the common false positive);
#   (d) an authoritatively missing endpoint is never exited (nothing to resume in
#       place - that is stuck-crewmate-recovery's case, not this one);
#   (e) revival relaunches into the SAME recorded worktree and never invokes any
#       worktree provider;
#   (f) a second death on the same task refuses and records a blocker instead of
#       reviving again;
#   (g) a refusal when the endpoint shows no exited-agent signature at all;
#   (h) a refusal ONLY for a finished worker - a reported result (done:/failed:)
#       paired with a recorded clean self-exit. A crew parked at needs-decision
#       or blocked, and a stale done: leftover whose exit was signalled or never
#       recorded, all stay revivable, because that leftover is the exact state
#       the 2026-08-04 crews died in;
#   (i) a backend send that fails leaves the revival budget unspent, so the next
#       genuine death is not refused for a relaunch that was never typed.
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-backend.sh"
# shellcheck source=/dev/null
. "$ROOT/bin/fm-revive-lib.sh"
# The finished-worker test borrows this library's status-line parsing, exactly as
# both production consumers do.
# shellcheck source=/dev/null
. "$ROOT/bin/fm-classify-lib.sh"

REVIVE="$ROOT/bin/fm-revive.sh"
TMP_ROOT=$(fm_test_tmproot fm-revive)
fm_git_identity fmtest fmtest@example.invalid

SESSION_ID='0199c0de-1111-2222-3333-444455556666'

banner_pane() {
  cat <<EOF
· Wrapping up
Total cost: \$1.42

Resume this session with: claude --resume $SESSION_ID
claw@mac firstmate %
EOF
}

busy_pane() {
  cat <<EOF
Resume this session with: claude --resume $SESSION_ID
· Reticulating splines (esc to interrupt)
EOF
}

idle_agent_pane() {
  cat <<'EOF'
 ✓ done thinking
╭────────────────────────────────────────╮
│ >                                      │
╰────────────────────────────────────────╯
EOF
}

# A fake tmux whose two answers are driven independently, because the signature
# needs BOTH and each test moves exactly one of them:
#   FM_FAKE_PANE_COMMAND - what #{pane_current_command} reports (a shell name
#                          means agent-free, a harness name means alive);
#   FM_FAKE_PANE_TEXT    - the capture-pane body.
# FM_FAKE_WINDOWS drives the session inventory, so an absent window reproduces
# the authoritatively-missing endpoint.
make_fake_tmux() {  # <dir> -> echoes fakebin path
  local dir=$1 fb
  fb=$(fm_fakebin "$dir")
  cat > "$fb/tmux" <<'SH'
#!/usr/bin/env bash
set -u
case "${1:-}" in
  list-windows)
    printf '%s\n' "${FM_FAKE_WINDOWS:-fm-task}" ;;
  display-message)
    if [ -n "${FM_FAKE_ALIVE_AFTER_SEND:-}" ] && [ -s "${FM_FAKE_ALIVE_AFTER_SEND}" ]; then
      cat "$FM_FAKE_ALIVE_AFTER_SEND"
    else
      printf '%s\n' "${FM_FAKE_PANE_COMMAND:-zsh}"
    fi ;;
  capture-pane)
    printf '%s\n' "${FM_FAKE_PANE_TEXT:-}" ;;
  send-keys)
    [ -z "${FM_FAKE_SEND_LOG:-}" ] || printf '%s\n' "$*" >> "$FM_FAKE_SEND_LOG"
    # A backend that cannot type into the endpoint at all (a tmux/herdr/orca
    # error), so the relaunch never reaches the pane.
    [ -z "${FM_FAKE_SEND_FAIL:-}" ] || { printf 'fake tmux: send-keys failed\n' >&2; exit 9; }
    # A relaunch makes the endpoint agent-bearing again, exactly as a real
    # `claude --resume` would, so fm-revive's wait loop can observe it.
    [ -z "${FM_FAKE_ALIVE_AFTER_SEND:-}" ] || printf '%s\n' claude > "$FM_FAKE_ALIVE_AFTER_SEND"
    ;;
esac
exit 0
SH
  chmod +x "$fb/tmux"
  # Any worktree provider call is a hard failure: in-place revival must never
  # allocate a second copy of the task's work.
  cat > "$fb/treehouse" <<'SH'
#!/usr/bin/env bash
printf 'treehouse must never be called during an in-place revival\n' >&2
exit 97
SH
  chmod +x "$fb/treehouse"
  printf '%s\n' "$fb"
}

reset_fakes() {
  FM_FAKE_PANE_COMMAND=zsh
  FM_FAKE_PANE_TEXT=""
  FM_FAKE_WINDOWS=fm-task
  FM_FAKE_SEND_LOG=""
  FM_FAKE_ALIVE_AFTER_SEND=""
  FM_FAKE_SEND_FAIL=""
  export FM_FAKE_PANE_COMMAND FM_FAKE_PANE_TEXT FM_FAKE_WINDOWS FM_FAKE_SEND_LOG FM_FAKE_ALIVE_AFTER_SEND FM_FAKE_SEND_FAIL
}

new_case() {  # <name> -> echoes case dir with state/ and a fakebin
  local d="$TMP_ROOT/$1"
  mkdir -p "$d/state"
  make_fake_tmux "$d" >/dev/null
  printf '%s\n' "$d"
}

# Read the exited signature against a case's own fake tmux. The PATH prefix is
# deliberately scoped to this subshell so one case's fakes never leak into the
# next; shellcheck's subshell-scope warnings are exactly that intent.
# shellcheck disable=SC2030,SC2031
sig_in_case() {  # <case-dir>
  ( PATH="$1/fakebin:$PATH"; fm_revive_exited_signature tmux fm:fm-task fm-task )
}

# --- (a)-(d) the signature itself -------------------------------------------

test_parses_the_resume_banner() {
  local out
  out=$(fm_revive_parse_resume "$(banner_pane)") || fail "banner text must parse"
  [ "$out" = "claude $SESSION_ID" ] || fail "parsed the wrong command/session id: '$out'"
  # The newest banner wins: a pane revived once already carries both.
  out=$(fm_revive_parse_resume "$(printf 'Resume this session with: claude --resume older-id\n%s\n' "$(banner_pane)")") \
    || fail "two banners must still parse"
  [ "$out" = "claude $SESSION_ID" ] || fail "the most recent banner must win, got '$out'"
  ! fm_revive_parse_resume "just some output" || fail "text with no banner must not parse"
  ! fm_revive_parse_resume "Resume this session with: claude" || fail "a banner with no --resume token must not parse"
  ! fm_revive_parse_resume "Resume this session with: claude --resume 'weird;rm -rf'" \
    || fail "a session id that is not a plain token must be rejected"
  pass "fm_revive_parse_resume: reads the newest banner's harness and session id, rejects everything else"
}

test_shell_prompt_with_banner_is_exited() {
  reset_fakes
  local d out
  d=$(new_case exited-shell)
  FM_FAKE_PANE_COMMAND=zsh
  FM_FAKE_PANE_TEXT=$(banner_pane)
  out=$(sig_in_case "$d") \
    || fail "a shell prompt showing the resume banner must be the exited signature"
  [ "$out" = "claude $SESSION_ID" ] || fail "exited signature reported '$out'"
  pass "exited signature: shell foreground process plus resume banner, with the session id parsed"
}

test_busy_agent_is_never_exited() {
  reset_fakes
  local d
  d=$(new_case busy-agent)
  # The banner is in the scrollback from an EARLIER exit, and the agent is live.
  FM_FAKE_PANE_COMMAND=claude
  FM_FAKE_PANE_TEXT=$(busy_pane)
  ! sig_in_case "$d" \
    || fail "a busy agent pane must never read as exited, even with a stale banner on screen"
  pass "exited signature: a busy agent is never exited (no double-driving a live pipeline)"
}

test_idle_alive_agent_is_never_exited() {
  reset_fakes
  local d
  d=$(new_case idle-agent)
  FM_FAKE_PANE_COMMAND=claude
  FM_FAKE_PANE_TEXT=$(idle_agent_pane)
  ! sig_in_case "$d" \
    || fail "an idle but alive agent must never read as exited"
  pass "exited signature: an idle-but-alive agent is never exited"
}

test_missing_endpoint_is_never_exited() {
  reset_fakes
  local d
  d=$(new_case missing-endpoint)
  FM_FAKE_WINDOWS=some-other-window
  FM_FAKE_PANE_TEXT=$(banner_pane)
  ! sig_in_case "$d" \
    || fail "an authoritatively missing endpoint must not read as exited (nothing to resume in place)"
  pass "exited signature: a missing endpoint is not an in-place revival case"
}

# The exit-capture clause has ONE owner, shared with bin/fm-spawn.sh's launch.
# Its correctness rests on reading $? into a variable on the very next command,
# before the timestamp's own command substitution can overwrite it - the naive
# inline form would record date's exit status instead of the agent's.
test_exit_capture_clause_has_one_shared_form() {
  local clause expected
  clause=$(fm_launch_exit_capture_clause "/home/state/task.agent-exit")
  expected="; fm_rc=\$?; printf '%s exit=%s\\n' \"\$(date -u +%Y-%m-%dT%H:%M:%SZ)\" \"\$fm_rc\" >> '/home/state/task.agent-exit'"
  [ "$clause" = "$expected" ] || fail "the shared exit-capture clause changed shape"$'\n'"expected: $expected"$'\n'"actual:   $clause"
  clause=$(fm_launch_exit_capture_clause "/home/state/it's odd.agent-exit")
  assert_contains "$clause" ">> '/home/state/it'\\''s odd.agent-exit'" "the clause did not quote an awkward path"
  ! fm_launch_exit_capture_clause "" || fail "an empty agent-exit path must not produce a clause"
  pass "fm_launch_exit_capture_clause: one shared clause, \$? read before the timestamp, path quoted"
}

# --- (e)-(g) the revival ----------------------------------------------------

make_revive_case() {  # <name> -> echoes "<case-dir>|<home>|<worktree>"
  local name=$1 d home wt
  d=$(new_case "$name")
  home="$d"
  wt="$d/wt"
  fm_git_init_commit "$wt"
  fm_write_meta "$home/state/task.meta" \
    "window=fm:fm-task" \
    "worktree=$wt" \
    "project=$d/project" \
    "harness=claude" \
    "kind=ship" \
    "mode=no-mistakes" \
    "yolo=off" \
    "model=sonnet" \
    "effort=high"
  printf 'working: implementing\n' > "$home/state/task.status"
  cat > "$d/fakebin/fake-send" <<'SH'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$FM_FAKE_STEER_LOG"
exit 0
SH
  chmod +x "$d/fakebin/fake-send"
  printf '%s|%s|%s\n' "$d" "$home" "$wt"
}

# shellcheck disable=SC2031  # the case fakebin prefix is intentional per invocation
run_revive() {  # <case-dir> <home> [args...]
  local d=$1 home=$2
  shift 2
  PATH="$d/fakebin:$PATH" \
    FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" \
    FM_REVIVE_WAIT=5 \
    FM_REVIVE_MAX="${FM_REVIVE_MAX_FOR_CASE:-1}" \
    FM_REVIVE_SEND_BIN="$d/fakebin/fake-send" \
    FM_FAKE_STEER_LOG="$d/steer.log" \
    "$REVIVE" task "$@" 2>&1
}

test_revives_in_the_same_worktree_without_a_provider() {
  reset_fakes
  local rec d home wt out status sends
  rec=$(make_revive_case revive-inplace)
  IFS='|' read -r d home wt <<EOF
$rec
EOF
  FM_FAKE_PANE_TEXT=$(banner_pane)
  FM_FAKE_PANE_COMMAND=zsh
  FM_FAKE_SEND_LOG="$d/send.log"
  # The fake tmux flips this file's content to `claude` on the first send-keys,
  # and the fake pane-command reader serves it back, so the wait loop sees the
  # resumed agent come up.
  FM_FAKE_ALIVE_AFTER_SEND="$d/alive"
  : > "$d/send.log"
  : > "$d/steer.log"

  out=$(run_revive "$d" "$home"); status=$?
  expect_code 0 "$status" "in-place revival should succeed"
  assert_contains "$out" "revived task" "revival did not report success"
  assert_contains "$out" "session=$SESSION_ID" "revival did not resume the banner's session id"
  assert_contains "$out" "worktree=$wt" "revival did not stay in the recorded worktree"

  sends=$(cat "$d/send.log")
  assert_contains "$sends" "--resume '$SESSION_ID'" "the resume command was not typed into the pane"
  assert_contains "$sends" "--dangerously-skip-permissions" "the resume command dropped the autonomy flag"
  assert_contains "$sends" "CLAUDE_CODE_DISABLE_BG_SHELL_PRESSURE_REAP=1" \
    "the resume command dropped the background-shell reaper mitigation"
  assert_contains "$sends" "--model 'sonnet' --effort 'high'" \
    "the revived session lost the task's recorded launch profile"
  assert_contains "$sends" "fm:fm-task" "the resume command went to a different endpoint"
  # The revived session must record its OWN end, through the same shared clause
  # every spawn launch carries: the finished-worker rule reads that file's newest
  # line as evidence about the session running now, so a revival that skipped it
  # would leave the guard reading the dead session's status forever.
  assert_contains "$sends" "; fm_rc=\$?; printf '%s exit=%s\\n'" \
    "the resume command lost the agent-exit capture clause"
  assert_contains "$sends" ">> '$home/state/task.agent-exit'" \
    "the revived session records its exit somewhere other than the task's agent-exit file"

  assert_grep "revived in place" "$home/state/task.status" "the revival was not recorded on the durable log"
  [ "$(cat "$home/state/task.revivals")" = 1 ] || fail "the revival was not counted"
  assert_grep "resumed it in place" "$d/steer.log" "the revived agent was not steered back to its work"
  pass "fm-revive: resumes the recorded session in the same worktree, records it, and steers the agent back"
}

test_second_death_escalates_instead_of_reviving_again() {
  reset_fakes
  local rec d home wt out status
  rec=$(make_revive_case revive-second-death)
  IFS='|' read -r d home wt <<EOF
$rec
EOF
  FM_FAKE_PANE_TEXT=$(banner_pane)
  FM_FAKE_PANE_COMMAND=zsh
  FM_FAKE_SEND_LOG="$d/send.log"
  : > "$d/send.log"
  : > "$d/steer.log"
  # The task already used its one in-place revival and died again.
  printf '1\n' > "$home/state/task.revivals"

  out=$(run_revive "$d" "$home"); status=$?
  expect_code 3 "$status" "a second death must refuse rather than revive again"
  assert_contains "$out" "already been revived" "the refusal did not explain itself"
  [ ! -s "$d/send.log" ] || fail "a refused revival must type nothing into the pane"
  assert_grep "blocked:" "$home/state/task.status" "the second death was not recorded as a blocker"
  [ "$(cat "$home/state/task.revivals")" = 1 ] || fail "a refused revival must not bump the counter"
  pass "fm-revive: a second death on the same task escalates as a blocker instead of retrying"
}

test_refuses_when_there_is_no_exited_signature() {
  reset_fakes
  local rec d home wt out status
  rec=$(make_revive_case revive-live-agent)
  IFS='|' read -r d home wt <<EOF
$rec
EOF
  # A live, busy agent with a stale banner on screen: the exact false positive
  # that would double-drive a validation run.
  FM_FAKE_PANE_COMMAND=claude
  FM_FAKE_PANE_TEXT=$(busy_pane)
  FM_FAKE_SEND_LOG="$d/send.log"
  : > "$d/send.log"

  out=$(run_revive "$d" "$home"); status=$?
  expect_code 2 "$status" "a live agent must not be revived"
  assert_contains "$out" "no exited-agent signature" "the refusal did not name the missing signature"
  [ ! -s "$d/send.log" ] || fail "a refused revival must type nothing into a live agent's pane"
  assert_absent "$home/state/task.revivals" "a refused revival must not count as one"
  pass "fm-revive: refuses to revive a live agent and leaves its pane untouched"
}

# (h) The finished-worker rule as a pure predicate. Both production consumers
# call this one function, so pinning it here pins the wake wording and the
# script's refusal at once.
test_finished_worker_predicate() {
  local dir state
  dir=$(new_case finished-worker-predicate); state="$dir/state"

  printf 'done: shipped\n' > "$state/a.status"
  printf '2026-08-04T09:00:00Z exit=0\n' > "$state/a.agent-exit"
  fm_revive_finished_worker "$state" a || fail "done: plus a clean exit=0 is a finished worker"
  printf 'failed: could not build\n' > "$state/a.status"
  fm_revive_finished_worker "$state" a || fail "failed: plus a clean exit=0 is a finished worker"

  # Parked, not finished: these are exactly the deaths worth reviving.
  printf 'needs-decision: pick A or B\n' > "$state/a.status"
  ! fm_revive_finished_worker "$state" a || fail "a crew parked at needs-decision: must stay revivable"
  printf 'blocked: no credentials\n' > "$state/a.status"
  ! fm_revive_finished_worker "$state" a || fail "a crew parked at blocked: must stay revivable"
  printf 'working: compiling\n' > "$state/a.status"
  ! fm_revive_finished_worker "$state" a || fail "a working: crew must stay revivable"

  # A done: line is not proof on its own - the exit record has to agree, and every
  # uncertainty fails toward reviving.
  printf 'done: shipped\n' > "$state/a.status"
  printf '2026-08-04T09:00:00Z exit=143\n' > "$state/a.agent-exit"
  ! fm_revive_finished_worker "$state" a || fail "a signalled exit is not a clean finish"
  printf '2026-08-04T09:00:00Z exit=0\n2026-08-04T09:30:00Z exit=137\n' > "$state/a.agent-exit"
  ! fm_revive_finished_worker "$state" a || fail "the MOST RECENT exit record must decide"
  printf 'agent gone, no status recorded\n' > "$state/a.agent-exit"
  ! fm_revive_finished_worker "$state" a || fail "an unparseable exit line is not a clean finish"
  : > "$state/a.agent-exit"
  ! fm_revive_finished_worker "$state" a || fail "an empty exit record is not a clean finish"
  rm -f "$state/a.agent-exit"
  ! fm_revive_finished_worker "$state" a || fail "a task with no exit record at all must stay revivable"
  pass "fm_revive_finished_worker: only a reported result plus a recorded clean self-exit; every uncertainty stays revivable"
}

# The same rule end to end. A worker that reported a result and then exited
# cleanly is refused; a parked crew and a stale done: leftover are revived.
test_refuses_only_a_finished_worker() {
  reset_fakes
  local rec d home wt out status verb
  for verb in "done" "failed"; do
    rec=$(make_revive_case "revive-finished-$verb")
    IFS='|' read -r d home wt <<EOF
$rec
EOF
    FM_FAKE_PANE_TEXT=$(banner_pane)
    FM_FAKE_PANE_COMMAND=zsh
    FM_FAKE_SEND_LOG="$d/send.log"
    : > "$d/send.log"
    printf '%s: the work reached a reported end\n' "$verb" >> "$home/state/task.status"
    printf '2026-08-04T09:00:00Z exit=0\n' > "$home/state/task.agent-exit"

    out=$(run_revive "$d" "$home"); status=$?
    expect_code 5 "$status" "a '$verb:' worker that exited cleanly must not be revived"
    assert_contains "$out" "finished worker" "the '$verb:' refusal did not name the finished worker"
    assert_contains "$out" "exited cleanly" "the '$verb:' refusal did not name the clean self-exit"
    [ ! -s "$d/send.log" ] || fail "a finished-worker refusal must type nothing into the pane"
    assert_absent "$home/state/task.revivals" "a finished-worker refusal must not count as a revival"
    assert_no_grep "revived in place" "$home/state/task.status" \
      "a finished-worker refusal must not record a revival on the durable log"
  done
  pass "fm-revive: refuses a worker that reported a result and then exited cleanly on its own"
}

# The cases the earlier, broader guard would have refused - including the exact
# 2026-08-04 shape, where a pre-validation done: leftover was still the last line
# when the harness died.
test_revives_a_parked_crew_and_a_stale_terminal_leftover() {
  reset_fakes
  local rec d home wt out status label last_line exit_line fixture
  # "<case>|<last status line>|<agent-exit content, empty for no record>"
  for fixture in \
    "revive-parked-decision|needs-decision: pick A or B|2026-08-04T09:00:00Z exit=0" \
    "revive-parked-blocked|blocked: no credentials|2026-08-04T09:00:00Z exit=0" \
    "revive-signalled-done|done: shipped before the validation round|2026-08-04T09:00:00Z exit=143" \
    "revive-unrecorded-done|done: shipped before the validation round|"; do
    IFS='|' read -r label last_line exit_line <<EOF
$fixture
EOF
    rec=$(make_revive_case "$label")
    IFS='|' read -r d home wt <<EOF
$rec
EOF
    FM_FAKE_PANE_TEXT=$(banner_pane)
    FM_FAKE_PANE_COMMAND=zsh
    FM_FAKE_SEND_LOG="$d/send.log"
    FM_FAKE_ALIVE_AFTER_SEND="$d/alive"
    : > "$d/send.log"
    : > "$d/steer.log"
    printf '%s\n' "$last_line" >> "$home/state/task.status"
    [ -z "$exit_line" ] || printf '%s\n' "$exit_line" > "$home/state/task.agent-exit"

    out=$(run_revive "$d" "$home"); status=$?
    expect_code 0 "$status" "$label should have been revived, not refused"
    assert_contains "$out" "revived task" "$label did not report a revival"
    assert_grep "--resume '$SESSION_ID'" "$d/send.log" "$label did not type the resume command"
    [ "$(cat "$home/state/task.revivals")" = 1 ] || fail "$label did not count its revival"
  done
  pass "fm-revive: a parked crew and a stale done: leftover with no clean-exit proof are still revived"
}

# (i) The budget is spent by the RELAUNCH. A send that never reached the endpoint
# must leave the count where it was, or the next genuine death is refused for an
# attempt that was never typed - and refused with a false blocked: line.
test_failed_send_does_not_burn_the_revival_budget() {
  reset_fakes
  local rec d home wt out status
  rec=$(make_revive_case revive-send-fails)
  IFS='|' read -r d home wt <<EOF
$rec
EOF
  FM_FAKE_PANE_TEXT=$(banner_pane)
  FM_FAKE_PANE_COMMAND=zsh
  FM_FAKE_SEND_LOG="$d/send.log"
  FM_FAKE_SEND_FAIL=1
  : > "$d/send.log"
  : > "$d/steer.log"

  out=$(run_revive "$d" "$home"); status=$?
  expect_code 6 "$status" "a backend send failure must report itself, not abort silently"
  assert_contains "$out" "could not type the resume command" "the send failure did not explain itself"
  assert_absent "$home/state/task.revivals" "a relaunch that was never typed must not spend the revival budget"
  assert_grep "could not be revived" "$home/state/task.status" "the failed send left no truthful record"
  assert_no_grep "revived in place" "$home/state/task.status" "a failed send must not claim a revival"
  [ ! -s "$d/steer.log" ] || fail "a failed send must not steer an agent that was never resumed"

  # And the next genuine attempt still has its one revival available.
  FM_FAKE_SEND_FAIL=""
  FM_FAKE_ALIVE_AFTER_SEND="$d/alive"
  out=$(run_revive "$d" "$home"); status=$?
  expect_code 0 "$status" "the retry after a failed send must still be allowed its one revival"
  [ "$(cat "$home/state/task.revivals")" = 1 ] || fail "the retry did not record the first real revival"
  pass "fm-revive: a backend send failure is reported, spends no revival, and leaves the retry available"
}

# A non-numeric FM_REVIVE_MAX must not fail the budget comparison and surface as
# the benign "nothing to revive" exit; it falls back to the documented default.
test_non_numeric_revive_max_falls_back_to_the_default() {
  reset_fakes
  local rec d home wt out status
  rec=$(make_revive_case revive-bad-max)
  IFS='|' read -r d home wt <<EOF
$rec
EOF
  FM_FAKE_PANE_TEXT=$(banner_pane)
  FM_FAKE_PANE_COMMAND=zsh
  FM_FAKE_SEND_LOG="$d/send.log"
  : > "$d/send.log"
  printf '1\n' > "$home/state/task.revivals"

  FM_REVIVE_MAX_FOR_CASE=one
  out=$(run_revive "$d" "$home"); status=$?
  FM_REVIVE_MAX_FOR_CASE=
  expect_code 3 "$status" "a non-numeric FM_REVIVE_MAX must still refuse a second death as a budget blocker"
  assert_contains "$out" "already been revived" "the budget refusal did not explain itself"
  [ ! -s "$d/send.log" ] || fail "a refused revival must type nothing into the pane"
  pass "fm-revive: a non-numeric FM_REVIVE_MAX falls back to the default instead of misreporting the refusal"
}

test_dry_run_reports_without_touching_the_pane() {
  reset_fakes
  local rec d home wt out status
  rec=$(make_revive_case revive-dry-run)
  IFS='|' read -r d home wt <<EOF
$rec
EOF
  FM_FAKE_PANE_TEXT=$(banner_pane)
  FM_FAKE_PANE_COMMAND=zsh
  FM_FAKE_SEND_LOG="$d/send.log"
  : > "$d/send.log"

  out=$(run_revive "$d" "$home" --dry-run); status=$?
  expect_code 0 "$status" "--dry-run should succeed"
  assert_contains "$out" "would revive task" "--dry-run did not report the planned revival"
  [ ! -s "$d/send.log" ] || fail "--dry-run must type nothing into the pane"
  assert_absent "$home/state/task.revivals" "--dry-run must not count a revival"
  pass "fm-revive: --dry-run reports the planned resume without touching the endpoint"
}

test_parses_the_resume_banner
test_shell_prompt_with_banner_is_exited
test_busy_agent_is_never_exited
test_idle_alive_agent_is_never_exited
test_missing_endpoint_is_never_exited
test_exit_capture_clause_has_one_shared_form
test_revives_in_the_same_worktree_without_a_provider
test_second_death_escalates_instead_of_reviving_again
test_refuses_when_there_is_no_exited_signature
test_finished_worker_predicate
test_refuses_only_a_finished_worker
test_revives_a_parked_crew_and_a_stale_terminal_leftover
test_failed_send_does_not_burn_the_revival_budget
test_non_numeric_revive_max_falls_back_to_the_default
test_dry_run_reports_without_touching_the_pane

echo "all fm-revive tests passed"
