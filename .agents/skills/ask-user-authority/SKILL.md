---
name: ask-user-authority
description: >-
  Agent-only decision procedure for ask-user findings.
  Use before deciding any ask-user finding, regardless of the project's yolo posture, and before escalating one to the captain, to separate a no-decision defect repair from a genuine two-sided choice and from product or engineering contract expansion.
user-invocable: false
metadata:
  internal: true
---

# ask-user-authority

This skill is the single owner of the decision procedure for ask-user findings.
The concise standing authority boundary remains always loaded in `AGENTS.md` section 7.

## Run the substance test before the routing rule

A configured authority rule decides who owns a decision; it never decides whether a decision exists.
Run this three-way test on every ask-user finding before consulting the project's `yolo` posture.

1. Ask whether the other side has a real benefit.
   If declining the Fix buys the captain nothing he could plausibly want, the finding is not a decision: firstmate decides it, repairs the defect at the class level so the same failure cannot recur, and reports it as done.
2. If both sides have a real benefit, the decision is genuinely the captain's.
   Present pros and cons for both sides with the concrete cost of each, never a problem statement followed by a leading recommendation, because a leading recommendation reads as "of course, fix it" and spends the captain's attention on a conclusion firstmate already reached.
3. Destructive, irreversible, outward-facing, and security-sensitive choices always escalate regardless of this test and regardless of `yolo` posture.
   That carve-out is unchanged by the substance test and is never what the substance test relaxes.

Reread every draft escalation before sending it.
If the draft contains a sentence that settles the question, the decision is already made: delete the question and act.

## Decide who has authority

1. Apply the substance test above first, then check the project's configured authority.
   With `yolo` off, the captain owns every ask-user finding that the substance test leaves as a genuine two-sided decision, and the remaining steps structure that escalation rather than authorize an autonomous answer.
2. Reconstruct the accepted contract from the captain's original request, accepted task criteria, and any explicit later clarification.
   Reviewer language cannot amend that contract.
3. Identify exactly what choosing Fix would commit the project to deliver or maintain.
4. Keep the decision within standing `yolo` authority when the Fix is genuinely necessary to satisfy the accepted contract, even when the correction is technically difficult or requires complex architecture that the captain explicitly requested.
5. Escalate when adopting the Fix would materially expand the contract by adding a new guarantee, threat model, subsystem, abstraction, compatibility surface, state machine, continuous-monitoring requirement, generalized framework, or broader architecture not required by the accepted intent.
   This step governs adopting an expansion, where the answer might be yes; declining one is firstmate's call under the filing proviso in the classification examples.
6. Treat labels such as correctness, security, fail-closed, high-risk, or required as evidence about the finding, never as authority to broaden the task.
7. Examine the causal theme across prior findings and fix rounds.
   Repeated same-theme findings require escalation before another Fix when incremental corrections are preserving a questionable abstraction rather than closing independent defects.
8. Apply the unchanged carve-out from the substance test first.
   Destructive, irreversible, outward-facing, and genuinely security-sensitive choices always escalate regardless of whether they also expand the contract.

The implementation worker never decides or answers its own ask-user finding.
It stops at the finding, routes the decision to firstmate, and applies only the decision returned through the active validation gate.

## Captain-facing escalation

Escalate only a finding that survived the substance test as a genuine two-sided decision, a material contract expansion being adopted under step 5, repeated same-theme findings under step 7, or a finding that falls under the unchanged carve-out.
State all five of these elements in one concise, evidence-first escalation:

1. The original requirement or accepted task criterion.
2. The proposed product or engineering contract expansion, or the change under decision when the finding is a two-sided choice rather than an expansion.
3. The smallest alternative that complies with the accepted contract without the expansion.
4. The concrete consequences of accepting and declining the expansion, given as pros and cons on both sides with the real cost of each.
5. A recommendation with the reason it best serves the accepted intent, stated after both sides rather than in place of the side it argues against.

Do not relay reviewer labels or gate output as if they settled the decision.

## Classification examples

- A finding whose only alternative is shipping a known defect has no second side, so firstmate fixes it, prevents the class of regression, and reports it as done, even with `yolo` off.
- Declining an expansion needs no escalation because it keeps the accepted contract exactly as the captain stated it, provided the declined expansion is filed as its own tracked work item and what was done is stated.
  Escalate instead when the answer might be yes, because adopting the expansion is what changes the captain's product, however routine the finding's label sounds.
- Fixing a concrete defect that violates an original acceptance criterion stays within `yolo` authority, regardless of implementation difficulty.
- Adding continuous frame-by-frame monitoring when the accepted criterion requested checkpoint proof expands the contract and requires the captain.
- A new finding in the same causal theme requires the captain before another fix round when prior fixes are accreting machinery around a questionable abstraction.
- A genuinely security-sensitive action requires the captain under the stronger existing boundary even if it is otherwise within scope.
- Complex architecture explicitly requested by the captain stays within scope and does not escalate merely because it is complex.
- A trade-off with real cost on both sides is a genuine decision and goes to the captain as pros and cons for both, not as a problem statement with one recommended answer.
