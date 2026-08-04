---
name: stuck-crewmate-recovery
description: >-
  Agent-only playbook for stuck or missing ordinary Firstmate direct reports.
  Use when the session-start digest reports an ordinary direct report's endpoint dead or its metadata has no window, after an exited-agent stale wake, or after a stale wake, looping pane, repeated confusion, an answered-by-brief question, an unresponsive crewmate, or a failed steer.
  Reconciles recorded work before escalating from targeted inspection through safe relaunch or failure.
user-invocable: false
metadata:
  internal: true
---

# stuck-crewmate-recovery

Use this playbook when the session-start digest reports an ordinary direct report's endpoint dead or its metadata has no window, or when a direct report is stale, looping, repeatedly confused, asking a question its brief already answers, unresponsive, or when a steer failed to land.

Load `harness-adapters` before sending an interrupt, exit command, resume command, or harness-specific skill invocation.
The target window's harness is recorded as `harness=` in `state/<id>.meta`.

## Session-start reconciliation for a dead ordinary direct report

This procedure covers ordinary `kind=ship` and `kind=scout` direct reports.
Load `secondmate-provisioning` instead for `kind=secondmate` recovery.

Treat the digest's endpoint result as a presence signal, not proof that the task's work or validation run is gone.
Read the targeted current state with `bin/fm-crew-state.sh <id>` before deciding to relaunch.
A no-mistakes run matched to the crew's branch and current code remains authoritative when the endpoint is dead: handle a terminal or parked run through the normal lifecycle, and keep supervising an active run instead of creating a duplicate worker.

When no authoritative run accounts for the task, inspect only its recorded backend and worktree inventory.
Use `treehouse status` for treehouse-backed tmux, herdr, zellij, or cmux tasks, and use the recorded `orca_worktree_id=` and `terminal=` for Orca tasks.
Do not sweep another home's endpoints or infer ownership from a matching window label.

Before relaunch, prove that no live agent still owns the recorded task and that the existing worktree remains available.
Preserve its uncommitted changes and commits, keep the same task identity, and resume or relaunch the recorded harness in that existing worktree with the same brief plus a concise progress note.
Do not use a fresh generic spawn while the recorded worktree is unaccounted for, because allocating another worktree can split one task across two copies.
If the worktree or ownership cannot be reconciled safely, leave all state intact and report the task failed or blocked with the conflicting evidence.

## Exited agent: revive in place, once

A stale wake whose reason names `exited-agent`, or a `bin/fm-crew-state.sh` line reporting `state: exited`, means something specific: the worker's harness process is gone, but its endpoint, worktree, branch, commits, and any running validation all survive.
This is not a wedge and not a finish, and it does not need the escalation ladder below.

Run `bin/fm-revive.sh <id>`.
It resumes the harness's own printed session in the same endpoint and worktree, records the revival, and steers the resumed worker back to its parked step.
It refuses rather than guessing: a live agent, a finished worker, a spent revival budget, a secondmate, an unrecorded resume form, or a missing worktree each stop it with the reason on stderr.
Never answer an exited agent with a fresh spawn - allocating another worktree splits one task across two copies of its work and can put two workers on one validation run.

A refusal as a finished worker (exit 5) means the task reported a result with `done:` or `failed:` AND `state/<id>.agent-exit` records a clean `exit=0` self-exit.
Read that status line and finish the task the ordinary way instead.
A crew parked at `needs-decision:` or `blocked:` is NOT covered by that refusal, and neither is a `done:` line whose agent exit was signalled or never recorded: those stay revivable on purpose, because a stale pre-validation status line is not proof the worker finished.

A refusal at the revival budget (exit 3) means this task's session has now died twice.
That is a real blocker: relay it to the captain with the evidence under `AGENTS.md` section 9 rather than retrying.

The remaining codes distinguish the rest: 2 no exited-agent signature, 6 the relaunch could never be typed into the endpoint (nothing was spent, so a retry is safe once the backend answers), and 7 the worker did come back but the steer did not land, so resend the steer rather than reviving again.

A crew that declared `paused:` or is `captain-held` is deliberately not revived even when its agent has exited, and its stale wake keeps the bounded pause cadence with no revival wording.

`docs/crewmate-session-death.md` owns the evidence, the `state/<id>.agent-exit` instrumentation to read after a death, and the per-harness banner and resume forms.

## Live-endpoint escalation

Escalate in order:

1. Peek the pane.
2. If the crewmate is waiting on a question its brief already answers, answer in one line via `FM_HOME=<this-firstmate-home> bin/fm-send.sh` from an active firstmate session unless `FM_HOME` is already set to the active firstmate home.
3. If the crewmate is confused or looping, interrupt with the adapter's interrupt key, then redirect with one corrective line.
   For example, for a single-Escape adapter: `FM_HOME=<this-firstmate-home> bin/fm-send.sh <window> --key Escape`.
4. If the crewmate is genuinely wedged after redirection, exit the agent with the adapter's exit command and relaunch with the same brief plus a `progress so far` note appended to it.
   Genuine wedging means looping, unresponsive, repeating the same obstacle, or truly dead.
   A low context reading is not wedging; modern harnesses auto-compact and keep going.
   The worktree and commits persist, so relaunch is cheap.
5. If a second relaunch fails too, write `failed` to the backlog and tell the captain the plain failure, preserved work, and consequence using `AGENTS.md` section 9; do not mention metadata, harness, window, or worktree unless the path itself is needed for action.
