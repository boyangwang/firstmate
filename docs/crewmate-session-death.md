# Crewmate session death: evidence, instrumentation, and in-place revival

A crewmate's harness process can end while the crewmate is idle, leaving its endpoint alive at a shell prompt under the harness's own resume banner.
Everything else survives: the worktree, the branch, the commits, and any `no-mistakes` round still running in the background.
This document records what was measured on 2026-08-04, what remains unproven, the instrumentation added so the next occurrence answers the open question, and the detection-and-revival path that keeps a death from costing fifteen minutes of dead air.

## What happened (2026-08-04)

Two crewmate sessions in one feature ended on their own while idle, each waiting out a long background `no-mistakes` round.
Both times the pane was left at a shell prompt showing `Resume this session with: claude --resume <session-id>`.

Both were noticed only on the THIRD stale escalation, roughly fifteen minutes of dead air each, and only because the repeated-wedge rule eventually forced a look at the pane itself.
The reason is specific and worth stating plainly: the background validation run kept running, so `bin/fm-crew-state.sh` read the run-step and reported `working`, and the watcher correctly absorbed each stale wake as provably-working.
Every silence-based signal agreed with that reading.
Nothing in the fleet looked at the one thing that had actually changed - the pane's own foreground process.

## Ruled out by measurement

- **Memory pressure on the machine.** The unified log shows no memory-pressure or jetsam event inside either death window. The day's only jetsam event was hours earlier and trimmed two Apple daemons, not `claude`.
- **A process-group kill from a background task.** Background tasks get their own process group, so a kill aimed at one does not reach the session.
- **Firstmate's own tooling.** No firstmate script sends an interrupt, exit, or kill on the paths involved.
- **An auto-update restart.** The recorded `version` field is identical on both sides of every gap (2.1.221).
- **The `no-mistakes` daemon.** It is a separate long-lived process and was unaffected.
- **A crash.** No crash report was produced for either death.

## Not sufficient on their own

Claude Code documents reapers that fit the general shape, and each has a switch:

| Knob | Documented behavior |
| --- | --- |
| `CLAUDE_CODE_DISABLE_BG_SHELL_PRESSURE_REAP=1` | By default, on macOS and Linux, Claude Code terminates a background shell started in the main session on an OS memory-pressure signal once the session has been idle 30 minutes with no turn or subagent running (v2.1.193+). |
| `CLAUDE_SUBAGENT_BG_SHELL_MAX_MS` | Background commands owned by a subagent are terminated after 60 minutes by default. |
| `CLAUDE_CODE_DISABLE_BG_EXIT_HANDOFF=1` | Relates to a supervisor stopping, restarting, or updating a session's process, carrying in-flight background work over. |

Checked against these two deaths, the pressure reaper does not explain them: the sessions had been idle about 15 minutes, not 30, and there was no memory-pressure signal in the window.
These knobs explain the "background command was stopped with no completion record" half of the shape, not the death of the session process itself.

The shape does match upstream `anthropics/claude-code` issue #81151 - the harness intermittently stopping background Bash tasks whose process tree contains nested `claude -p` children while the session is idle.

## Still unproven

What terminated the session process is not established, and there is no OS-level record of it.
The mitigation below is applied because it is the one named reaper that can be switched off and cannot make anything worse; it is not a diagnosis.

## Instrumentation: `state/<id>.agent-exit`

`bin/fm-spawn.sh` appends a harness-agnostic exit-capture clause to every launch command it types into a task's pane shell:

```
<launch command>; fm_rc=$?; printf '%s exit=%s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$fm_rc" >> <state>/<id>.agent-exit
```

The status is captured into `fm_rc` on the very next command, before the timestamp's own command substitution can overwrite `$?`.
When the agent ends for any reason, that file gains one line, and the line settles the question the two deaths could not answer:

- `exit=0` - the harness exited cleanly, on its own.
- `exit=143` - SIGTERM: something signalled it.
- `exit=137` - SIGKILL.
- any other status - a harness-specific failure exit.

The clause is deliberately applied to every harness, including the raw-launch escape hatch for unverified adapters, because it wraps the pane shell's view of the launch rather than anything harness-specific - and an unverified adapter is where evidence about a death is worth the most.

It is applied to every LAUNCH, not only the first one: `bin/fm-revive.sh` appends the same clause to the `--resume` command it types, so a revived session records its own end too.
`bin/fm-launch-flags-lib.sh` owns the clause as `fm_launch_exit_capture_clause` and both callers append it through that one helper, so a spawn launch and a revive launch cannot drift apart.
This matters beyond tidiness, because the finished-worker rule below reads the file's most recent line as evidence about the session running NOW.
A revival that skipped the clause would leave that line describing the session that already died, and the guard would keep answering from it for the rest of the task's life.

`bin/fm-teardown.sh` removes the file with the task's other state.

## Mitigation: the pressure reaper

Claude crewmate and secondmate launches now carry `CLAUDE_CODE_DISABLE_BG_SHELL_PRESSURE_REAP=1` alongside the existing `CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false`.
It is scoped to firstmate-launched agents through `bin/fm-spawn.sh` and never touches the captain's global config.
The in-place resume command in `bin/fm-revive-lib.sh` carries the same pair, so a revived session is not silently launched with weaker settings than the original.

## Detection: the exited-agent signature

`bin/fm-revive-lib.sh` owns the signature, and it requires two independent facts:

1. the endpoint's foreground process is a plain shell - the backend's recovery-grade agent state (`fm_backend_agent_state`) is exactly `dead`, not `missing`, `ambiguous`, `unreadable`, or `unverified`;
2. the pane tail carries the harness's resume banner, `Resume this session with: <command> --resume <session-id>`.

Either fact alone is too weak.
A shell foreground process alone also describes a crewmate that shelled out; a banner alone also describes scrollback from an earlier exit the crewmate has since been relaunched over.
Requiring both, and treating anything less as not-exited, is what keeps a live agent from being classified exited - the failure that would matter most here, because reviving a live crewmate would put two agents on one validation run.

The banner is also the only trustworthy source of the session id: it is the id the harness itself just wrote, rather than one firstmate guessed or cached.

Banner evidence per harness:

| Harness | Exit banner | In-place resume form | Evidence |
| --- | --- | --- | --- |
| claude | `Resume this session with: claude --resume <session-id>` | `claude --dangerously-skip-permissions --resume <id>` | Observed on both 2026-08-04 deaths (Claude Code 2.1.221) |
| grok | `Resume this session with: grok --resume <session-id>` | `grok --always-approve --resume <id>` | harness-adapters, verified grok 0.2.103 |
| codex | not recorded | `codex resume <session-id>` exists, but the banner text is unverified | - |
| opencode | not recorded | `opencode --continue` resumes, but carries no session id | - |
| pi | not recorded | - | - |

A harness outside the supported set can still be reported as exited if its banner happens to match, but `fm_revive_resume_command` refuses to invent a resume form for it, so revival escalates instead of guessing.

Backends: the signature works wherever `fm_backend_agent_state` is implemented - tmux and herdr.
Zellij, Orca, and cmux report `unverified`, so those endpoints are never classified exited and their tasks keep the previous stale behavior.

## `exited` as a first-class crew state

`bin/fm-crew-state.sh` reports the signature as `state: exited · source: pane · ...`, with the harness and resumable session id in the detail.

The check runs BEFORE the `no-mistakes` run lookup, deliberately.
An exited agent makes the run-step's `working` verdict actively misleading: the run keeps going, but nobody is left to answer its next gate.
That inversion is exactly what let both deaths hide behind a healthy-looking pipeline.

`exited` is distinct from `unknown` on purpose.
`unknown` reads as an infrastructure failure with no obvious next step; `exited` names a specific, recoverable condition where all the work survives.

Cost: the cheap half of the check runs first.
One endpoint state read happens per crew-state call, and only a confidently agent-free endpoint pays for the pane capture, so a live crew's read is unchanged apart from that single probe.

## Revival: `bin/fm-revive.sh`

`bin/fm-classify-lib.sh` maps the state to an `exited` absorb class, which is never absorbed, and `bin/fm-watch.sh` surfaces it on the FIRST sighting of the stale hash with a wake reason that names the recovery:

```
stale: <window> (exited-agent: the worker's session exited while its worktree and any running validation survived - revive it in place with bin/fm-revive.sh <task>, never spawn a replacement)
```

`bin/fm-revive.sh` then resumes the session in the same endpoint and worktree, and steers the resumed agent back to its parked step.
It never allocates a worktree and never calls a worktree provider: a fresh spawn would split one task across two copies of its work.
It takes the same per-task lock `bin/fm-spawn.sh` takes, so a revival and a spawn for one task cannot race.

Its refusals are the contract:

- no exited-agent signature, including a live agent (exit 2);
- a finished worker: the task reported a result and its agent then exited cleanly on its own (exit 5);
- the task's revival budget is spent - `FM_REVIVE_MAX`, default 1 (exit 3);
- `kind=secondmate`, which the secondmate-provisioning skill owns;
- a harness with no recorded resume form, or a conflict between the recorded harness and the banner the endpoint printed;
- a missing worktree, because there is then nothing intact to resume into.

The finished-worker refusal exists because the signature cannot see the difference on its own.
A crewmate that reported `done:` and then ended its own session leaves exactly the same agent-free pane and resume banner as one that died mid-run, so resuming it would put a finished worker back onto finished work.

That refusal requires TWO facts, and every uncertainty leaves the task revivable.

The first is a reported RESULT: a `done:` or `failed:` last status line.
`needs-decision:` and `blocked:` are deliberately excluded, because they mean the crew is parked awaiting firstmate, and a crew whose harness died while parked there is exactly the case worth reviving.

The second is a clean self-exit recorded in `state/<id>.agent-exit`, whose most recent line must read `exit=0`.
That line is current evidence rather than history because every launch, including a revival's `--resume`, carries the exit-capture clause described above.
The status log alone is not proof: a crew's log gets no new entry once firstmate hands it to a validation round, so a pre-validation `done:` leftover can stand for the whole duration of that round - the exact state both 2026-08-04 crews were in when they died.
A signalled exit, an absent file (every task spawned before this instrumentation), an unreadable file, or an unparseable last line all leave the task revivable, because an unnecessary revival is recoverable while a refused revival reproduces the original incident.

`bin/fm-revive-lib.sh` owns this rule as `fm_revive_finished_worker`, borrowing `bin/fm-classify-lib.sh` for the status-line parsing, and both `bin/fm-revive.sh` and `bin/fm-watch.sh` call it so the script and the wake reason can never disagree about one crew.

Every other outcome has its own exit code so a caller can branch on it: 0 revived, 1 usage or environment error, 4 the relaunch was typed but no agent came back, 6 the relaunch could not be typed at all (no revival is spent, and the counter is rolled back), 7 the agent came back but the follow-up steer did not land.

A second death on the same task is a real blocker rather than another silent retry, so that refusal also appends a `blocked:` line to the task's durable log before exiting non-zero.
A successful revival appends its own `working:` line and counts itself in `state/<id>.revivals`, so a pathological revive loop is visible in the record rather than hidden.

The watcher does not run the revival itself, deliberately.
It is a zero-token bash loop that today never mutates the fleet beyond its own queue and markers, and launching an agent from inside it would be a large new authority in the one process that must stay cheap and singleton-safe.
Instead the deterministic half - detection, classification, and the exact recovery command - is carried in the wake reason, so acting on it does not depend on the supervisor remembering what this particular stale meant.

One deliberate exception: a crew that declared `paused:` or is `captain-held` keeps the existing bounded dead-agent cadence rather than being revived automatically.
That crew is intentionally idle, and resuming it could restart work the captain wanted held.
`pause_state_class` in `bin/fm-watch.sh` enforces this by testing the declared pause before an `exited` verdict can become actionable, so the wake never carries the revival instruction for a held crew.

A second exception belongs to the same family: a crew that reported a result and then exited cleanly surfaces as an ordinary `stale:` wake with no revival wording, so the supervisor peeks and tears down exactly as before.

## The cure this is not

The upstream workaround for the background-task shape is to run the long round OUTSIDE the session's process scope and poll a status file instead of holding it in the session's process tree.
That would change how every crewmate drives `no-mistakes`, so it is a separate decision for the captain, not part of this repair.
Everything above is the safety net.

## Maintaining this file

Update the evidence tables when a new death produces a `state/<id>.agent-exit` line, when a harness's banner or resume form is verified, or when the upstream cause is established.
Record dates, versions, exact commands, and exact output; keep assumptions clearly separated from measurements.
