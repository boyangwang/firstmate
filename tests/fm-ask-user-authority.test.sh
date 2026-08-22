#!/usr/bin/env bash
# Scenario regressions for ask-user authority.
#
# Hi Bit PR 148 is motivating evidence only: yolo approved 31 ask-user finding
# groups, and a later audit classified 14 of 32 rounds as over-engineered after
# checkpoint-based gameplay verification expanded into continuous adversarial
# 60 Hz browser proof.
# The tests below enforce the general contract boundary without naming that
# project in the runtime policy.
# shellcheck disable=SC2016
set -u

# shellcheck source=tests/lib.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

AGENTS="$ROOT/AGENTS.md"
OWNER="$ROOT/.agents/skills/ask-user-authority/SKILL.md"
BRIEF="$ROOT/bin/fm-brief.sh"
SECONDMATE="$ROOT/.agents/skills/secondmate-provisioning/SKILL.md"
TMP_ROOT=$(fm_test_tmproot fm-ask-user-authority)

approval_contract() {
  awk '
    /^### Selected delivery path and approval authority$/ { found = 1; next }
    found && /^### Validate$/ { exit }
    found { print }
  ' "$AGENTS"
}

test_owner_and_always_loaded_boundary() {
  local contract trigger_count
  contract=$(approval_contract)

  assert_contains "$contract" "only within the captain's original request and accepted task criteria" \
    "standing authority lost the accepted-contract boundary"
  assert_contains "$contract" 'never approves an ask-user Fix that would materially expand that product or engineering contract' \
    "standing authority lost the contract-expansion exception"
  assert_contains "$contract" 'every ask-user finding that carries a genuine second side' \
    "standing authority routes ask-user findings without the substance test"
  assert_contains "$contract" 'whose alternative has no real benefit is not a decision' \
    "standing authority no longer lets firstmate settle a no-second-side finding"
  assert_contains "$contract" 'fixes the defect at the class level so it cannot recur' \
    "no-second-side repair lost its class-level regression requirement"
  assert_contains "$contract" 'A configured authority rule routes decisions and never substitutes for that substance test.' \
    "standing authority still lets a routing rule stand in for the substance test"
  assert_not_contains "$contract" 'the captain owns ask-user findings, PR merges' \
    "standing authority reverted to routing every ask-user finding to the captain"
  assert_contains "$contract" 'Complexity alone is not expansion' \
    "standing authority incorrectly treats complexity as expansion"
  assert_contains "$contract" 'load `ask-user-authority`' \
    "standing authority lost the detailed-procedure trigger"
  assert_contains "$contract" 'implementation worker never answers its own finding' \
    "implementation worker can answer its own finding"

  assert_present "$OWNER" "ask-user authority owner is missing"
  assert_grep 'name: ask-user-authority' "$OWNER" "ask-user authority skill has the wrong name"
  assert_grep 'user-invocable: false' "$OWNER" "ask-user authority skill must be agent-only"
  assert_grep 'single owner of the decision procedure for ask-user findings' "$OWNER" \
    "ask-user authority skill does not declare ownership"
  assert_grep 'the captain owns every ask-user finding that the substance test leaves as a genuine two-sided decision' "$OWNER" \
    "detailed procedure lost the yolo-off routing rule for genuine decisions"
  assert_no_grep 'With `yolo` off, every ask-user finding belongs to the captain' "$OWNER" \
    "detailed procedure still routes every ask-user finding to the captain with yolo off"
  trigger_count=$(grep -Fc -- '- `ask-user-authority` -' "$AGENTS")
  [ "$trigger_count" -eq 1 ] || fail "ask-user-authority must have exactly one section 13 trigger, found $trigger_count"
  assert_no_grep 'Hi Bit' "$AGENTS" "AGENTS.md encoded an incident-specific authority rule"
  assert_no_grep 'Hi Bit' "$OWNER" "authority owner encoded an incident-specific rule"
  pass "ask-user authority has one conditional owner and a concise always-loaded boundary"
}

test_concrete_required_defect_stays_autonomous() {
  assert_grep 'genuinely necessary to satisfy the accepted contract' "$OWNER" \
    "required concrete corrections no longer stay within standing authority"
  assert_grep 'Fixing a concrete defect that violates an original acceptance criterion stays within `yolo` authority' "$OWNER" \
    "concrete acceptance-criterion defect scenario is missing"
  pass "required concrete defect correction stays within yolo authority"
}

test_continuous_monitoring_expansion_escalates() {
  assert_grep 'continuous-monitoring requirement' "$OWNER" \
    "continuous monitoring is not classified as a possible contract expansion"
  assert_grep 'continuous frame-by-frame monitoring when the accepted criterion requested checkpoint proof expands the contract' "$OWNER" \
    "checkpoint-to-continuous-monitoring escalation scenario is missing"
  pass "continuous frame-by-frame proof escalates when only checkpoints were requested"
}

test_repeated_same_theme_escalates_before_another_round() {
  assert_grep 'Repeated same-theme findings require escalation before another Fix' "$OWNER" \
    "same-theme findings do not stop another autonomous fix round"
  assert_grep 'preserving a questionable abstraction rather than closing independent defects' "$OWNER" \
    "same-theme escalation lost its causal distinction"
  pass "repeated abstraction-preserving findings escalate before another fix round"
}

# The substance test is the fix for a routing rule applied as if it were the
# whole test: firstmate mailed the captain findings whose only alternative was
# shipping a known defect, because the project was `yolo` off.
test_substance_test_precedes_the_routing_rule() {
  assert_grep 'never decides whether a decision exists' "$OWNER" \
    "a routing rule can still stand in for the substance test"
  assert_grep 'before consulting the project' "$OWNER" \
    "the substance test does not run before the configured authority"
  assert_grep 'Ask whether the other side has a real benefit' "$OWNER" \
    "the substance test lost its first question"
  assert_grep 'the finding is not a decision: firstmate decides it' "$OWNER" \
    "a finding with no second side is still escalated"
  assert_grep 'repairs the defect at the class level so the same failure cannot recur' "$OWNER" \
    "a no-second-side repair lost its class-level regression requirement"
  assert_grep 'has no second side, so firstmate fixes it' "$OWNER" \
    "the no-second-side scenario is missing"
  pass "the substance test runs before the configured authority rule"
}

test_genuine_decision_reaches_the_captain_with_both_sides() {
  assert_grep 'If both sides have a real benefit, the decision is genuinely the captain' "$OWNER" \
    "a genuine two-sided decision no longer belongs to the captain"
  assert_grep 'Present pros and cons for both sides with the concrete cost of each' "$OWNER" \
    "a genuine decision can still be escalated without both sides"
  assert_grep 'never a problem statement followed by a leading recommendation' "$OWNER" \
    "the leading-recommendation escalation format is still permitted"
  assert_grep 'pros and cons on both sides with the real cost of each' "$OWNER" \
    "the five escalation elements lost the both-sides format"
  assert_grep 'A trade-off with real cost on both sides is a genuine decision' "$OWNER" \
    "the genuine two-sided decision scenario is missing"
  pass "a genuine decision reaches the captain with both sides costed"
}

test_self_settling_draft_is_acted_on_not_asked() {
  assert_grep 'Reread every draft escalation before sending it' "$OWNER" \
    "the pre-send self-check is missing"
  assert_grep 'a sentence that settles the question, the decision is already made' "$OWNER" \
    "a self-settling draft can still be sent as a question"
  assert_grep 'delete the question and act' "$OWNER" \
    "the self-check states no corrective action"
  pass "a self-settling draft escalation is acted on instead of asked"
}

# The risk carve-out is the one part of the escalation rule the substance test
# never relaxes. Assert it term by term in BOTH tracked places, and pin every
# AGENTS.md cross-reference of it, so a later edit that widens firstmate's
# autonomy cannot quietly drop a term while rewording the rest.
test_risk_carve_out_cannot_be_relaxed() {
  local contract term
  contract=$(approval_contract)

  for term in destructive irreversible outward-facing security-sensitive; do
    printf '%s\n' "$contract" | grep -Fqi -- "$term" \
      || fail "AGENTS.md section 7 carve-out lost '$term'"
    grep -Fqi -- "$term" "$OWNER" \
      || fail "ask-user authority carve-out lost '$term'"
  done

  assert_contains "$contract" 'destructive, irreversible, outward-facing, and security-sensitive choices remain stronger captain boundaries under either posture' \
    "section 7 carve-out no longer holds under both yolo postures"
  assert_grep 'destructive, irreversible, outward-facing, and security-sensitive captain boundaries' "$AGENTS" \
    "the section 1 cross-reference drifted from the section 7 carve-out"
  assert_grep 'Anything destructive, irreversible, outward-facing, or security-sensitive' "$AGENTS" \
    "the section 9 captain-escalation list drifted from the section 7 carve-out"
  assert_grep 'destructive actions, irreversible actions, outward-facing actions, or security-sensitive choices' "$AGENTS" \
    "the away-mode carve-out drifted from the section 7 carve-out"
  assert_grep 'decides every finding outside the stronger captain boundaries that the substance test leaves with no genuine second side' "$AGENTS" \
    "the Validate needs-decision line lost its carve-out boundary"
  assert_grep 'Destructive, irreversible, outward-facing, and security-sensitive choices always escalate regardless of this test and regardless of `yolo` posture' "$OWNER" \
    "the substance test no longer exempts the risk carve-out"
  assert_grep 'never what the substance test relaxes' "$OWNER" \
    "the carve-out can be read as relaxed by the substance test"
  assert_grep 'Destructive, irreversible, outward-facing, and genuinely security-sensitive choices always escalate' "$OWNER" \
    "the authority steps lost the widened carve-out"
  pass "the risk carve-out survives intact in both tracked places"
}

# Declining a contract expansion is firstmate's call ONLY because the declined
# expansion stays on the record. Without the filing proviso the bullet reads as
# permission to make any contract-expanding finding silently disappear, which is
# the opposite failure to the one the substance test fixes.
test_declined_expansion_stays_on_the_record() {
  assert_grep 'filed as its own tracked work item and what was done is stated' "$OWNER" \
    "declining an expansion no longer has to leave a tracked record"
  assert_grep 'Escalate instead when the answer might be yes' "$OWNER" \
    "the declining-an-expansion bullet lost its adopt-side escalation trigger"
  assert_grep 'This step governs adopting an expansion' "$OWNER" \
    "step 5 no longer reconciles with the declining-an-expansion bullet"
  assert_grep 'a material contract expansion being adopted under step 5' "$OWNER" \
    "captain-facing escalation dropped the step 5 contract-expansion trigger"
  assert_grep 'repeated same-theme findings under step 7' "$OWNER" \
    "captain-facing escalation dropped the step 7 repeated-same-theme trigger"
  pass "a declined contract expansion stays on the record and adopting one still escalates"
}

test_stronger_security_boundary_survives() {
  assert_grep 'genuinely security-sensitive choices always escalate' "$OWNER" \
    "security-sensitive choices no longer use the stronger captain boundary"
  assert_grep 'genuinely security-sensitive action requires the captain under the stronger existing boundary' "$OWNER" \
    "security-sensitive scenario is missing"
  pass "genuinely security-sensitive action still escalates"
}

test_explicit_complex_architecture_stays_in_scope() {
  assert_grep 'complex architecture that the captain explicitly requested' "$OWNER" \
    "explicitly requested complex architecture is not protected from complexity-only escalation"
  assert_grep 'does not escalate merely because it is complex' "$OWNER" \
    "complexity alone still triggers escalation"
  pass "explicitly requested complex architecture stays autonomous"
}

test_reviewer_labels_are_evidence_not_authority() {
  for label in correctness security fail-closed high-risk required; do
    assert_grep "$label" "$OWNER" "reviewer-label evidence rule is missing '$label'"
  done
  assert_grep 'never as authority to broaden the task' "$OWNER" \
    "reviewer labels can still broaden the accepted contract"
  pass "reviewer risk labels remain evidence rather than expansion authority"
}

test_captain_escalation_is_decision_ready() {
  for phrase in \
    'original requirement or accepted task criterion' \
    'proposed product or engineering contract expansion' \
    'smallest alternative that complies with the accepted contract' \
    'consequences of accepting and declining the expansion' \
    'recommendation with the reason'; do
    assert_grep "$phrase" "$OWNER" "captain-facing escalation lost '$phrase'"
  done
  pass "contract-expansion escalation carries all five decision elements"
}

test_primary_and_secondmate_instruction_generation() {
  local home ship charter
  home="$TMP_ROOT/home"
  mkdir -p "$home/data"

  FM_HOME="$home" FM_ROOT_OVERRIDE="$ROOT" \
    "$BRIEF" authority-worker sample >/dev/null 2>&1
  ship="$home/data/authority-worker/brief.md"
  assert_grep 'ask-user findings are never yours to answer' "$ship" \
    "generated implementation brief lets the worker own an ask-user decision"
  assert_grep "Firstmate applies the authority contract in its \`AGENTS.md\`" "$ship" \
    "generated implementation brief bypasses the primary authority owner"
  assert_grep "silently bypass firstmate's authority check and any required captain escalation" "$ship" \
    "generated implementation brief permits silent ask-user auto-resolution"
  assert_no_grep 'the captain, not you, owns the ask-user decisions' "$ship" \
    "generated implementation brief retained conflicting captain-only wording"

  FM_HOME="$home" FM_ROOT_OVERRIDE="$ROOT" FM_SECONDMATE_CHARTER='Handle sample work.' \
    "$BRIEF" authority-mate --secondmate --no-projects >/dev/null 2>&1
  charter="$home/data/authority-mate/brief.md"
  assert_grep 'The local `AGENTS.md` is your job description' "$charter" \
    "generated secondmate charter does not load the tracked authority boundary"
  assert_grep 'purely local fast-forward of tracked files' "$SECONDMATE" \
    "secondmate update owner no longer carries tracked instructions into homes"
  assert_grep 'AGENTS.md re-read' "$SECONDMATE" \
    "running secondmates are not told to re-read updated tracked authority"
  assert_no_grep 'continuous frame-by-frame monitoring' "$charter" \
    "generated secondmate charter duplicated the detailed authority procedure"
  pass "primary workers and secondmates receive the authority rule through their normal instruction owners"
}

test_owner_and_always_loaded_boundary
test_concrete_required_defect_stays_autonomous
test_continuous_monitoring_expansion_escalates
test_repeated_same_theme_escalates_before_another_round
test_substance_test_precedes_the_routing_rule
test_genuine_decision_reaches_the_captain_with_both_sides
test_self_settling_draft_is_acted_on_not_asked
test_risk_carve_out_cannot_be_relaxed
test_declined_expansion_stays_on_the_record
test_stronger_security_boundary_survives
test_explicit_complex_architecture_stays_in_scope
test_reviewer_labels_are_evidence_not_authority
test_captain_escalation_is_decision_ready
test_primary_and_secondmate_instruction_generation
