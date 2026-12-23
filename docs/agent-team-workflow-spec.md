# Agent team workflow

## Purpose and principles

A team of Claude Code agents takes a task from approved spec to a review-ready branch, escalating major questions to the user. The main goal is to use a pipeline of somewhat adversarial roles to achieve a more consistent, higher standard of output than using a single agent.

- **Done is defined before work starts** and no agent can relax the definition.
- **No silent guesses.** An agent may make a choice the plan does not cover, but it records the choice and carries on. Only the show-stoppers in Escalation stop the pipeline.
- **Code routes, agents work.** A script decides who runs next from the task's artefacts, and hooks enforce it, not agent judgement.
- **Each role works independently.** A role adds value only if it runs in a fresh context, with a different brief, ideally grounded in something executable.
- **State lives on disk.** Each agent starts fresh and reads the task folder; nothing depends on conversation history. Pipeline state is derived from committed artefacts, not stored.
- **The plan is the user's only channel.** Every answer, correction and change of scope reaches the agents as a revision to the plan, so the plan stays the single definition of done.
- **Trust is earned with evidence.** The user's revisions to each plan form a record of where the plan fell short, and the pipeline automates more only when that record shows it can do so safely.

## Roles

### planner

- Responsible for authoring the definition of done, alongside the user, and for revising it when the user answers a question or corrects the work.
- Opus 5.5. If only one role can be a top-level model, make it this one.
- Reads the entire project.
- Writes only `.tasks/**/plan.md`.

### runner

- Responsible for dispatching the role that `scripts/next.sh` names.
- Sonnet 5.5
- Runs as an interactive session while the user is present. It may become a shell loop once the user stops watching.
- May retry a step after a transient failure, or answer a role's question to it that `plan.md` or `log.md` already answers, quoting the line. It may not interpret an ambiguous spec, change scope, or waive an issue.
- Reads `.tasks/`, and the branch's diff for the PR summary.
- Writes nothing. Hooks record each stage, and a Bash guard denies it any git write or any write under `.tasks/`.

### test-engineer

- DEFERRED FOR NOW
- Responsible for assessing whether existing tests prove the definition of done, and for writing any tests to cover any logical gaps. Any newly written tests should fail the pipeline.
- Sonnet 5.5

### engineer

- Responsible for implementation and tests, including acceptance tests while the test-engineer is deferred. Runs the test suites that cover what it changed, and iterates until they pass.
- Opus 5.5
- Reads the entire project.
- Writes `apps/*`, `tests/`, `contracts/`, `rabbitmq/`, files at the root such as `compose.yaml` (except the exclusions noted below), and entries in `log.md` (via `scripts/log.sh`).
- Must not write to `plan.md`, dotfiles (such as `.gitignore`), `CLAUDE.md`, or the root `README.md`

### technical-writer

- Responsible for ensuring the documentation reflects the current state of the project. Formalises significant decisions in `log.md` into ADRs.
- Sonnet 5.5
- Reads the entire project.
- Writes to `**/docs/`, `./**/README.md`, and entries in `log.md` through `scripts/log.sh`. It changes only the Status line of an existing ADR, because an ADR's substance is immutable.
- Must not write to `plan.md`, the root `README.md`, or this spec

### reviewer

- Responsible for running the full suite, `scripts/check.sh`, catching every change that traces to neither a line of `plan.md` nor a logged decision, ruling on each logged decision, checking that no observation describes a fault in the task's own work, ensuring all tests pass, probing for any logical gaps, ruling on the judged criteria, and checking the alignment between docs and code.
- Opus 5.5. This should always be at least as strong as the engineer.
- Reads the entire project.
- Writes `review.jsonl` through `scripts/review.sh`, and `ruling` entries in `log.md` through `scripts/log.sh`.

### delivery-retro

- DEFERRED FOR NOW. Until then, the retro is a query over `plan.md`, `log.md`, `review.jsonl` and `transitions.jsonl` (see Retro).
- Responsible for assessing the process output by stage and creating a report across several tasks, not after each one. Used to hone future prompts and to pick example plans.
- Opus 5.5
- Reads only `.tasks/`.
- Writes only `.tasks/retro.md`

The test-engineer, engineer, and technical-writer roles can collectively be referred to as authoring roles.

## Workflow

1. The planner works alongside the user to determine the next task and to draft the plan, creating `.tasks/<name>/` in the process.
2. The user approves the plan with `scripts/approve.sh`, which creates a lockfile checksum for the plan, commits, then moves the task into its own worktree, named after the task, on branch `task/<name>`. The branch names the task: every script and hook reads the task from it. Outside a task branch, the planner's draft is named by `.tasks/current`, which git does not track.
3. The user starts the runner agent in the task worktree with `claude --agent runner`. Passing `--start` to the approval script automates this step.
4. The runner asks `scripts/next.sh` for the next role, dispatches it, and repeats. `next.sh` derives the state from the task's artefacts (see State), so nothing tracks it by hand.
5. Each round consists of the following dispatch sequence:
    1. The test-engineer writes acceptance tests that fail against the current code.
    2. The engineer implements until the test suites that cover its change pass.
    3. The technical-writer updates the docs.
    4. The reviewer runs the full suite, checks for unrecorded decisions, rules on each logged decision, checks coverage, the judged criteria and the docs, then writes a review.
6. On a pass, the runner writes a PR summary in chat that lists each logged decision with its location, and prompts the user for a final review. On a fail, the runner dispatches the owner of each must-fix issue, then the technical-writer, then the reviewer. After three failed rounds since the plan was last approved, the pipeline halts, and the user revises the plan to settle the open issues.
7. The user reads the diff, the summary and the decisions. A decision or a piece of code that needs guidance becomes a revision to the plan (see Revisions). Once the user re-approves the plan, the runner dispatches the engineer with the new revisions, then the technical-writer, then the reviewer, who checks the work against the revised plan. Before raising the PR, the user runs `scripts/finish.sh`, which fails while the pipeline is not ready.
8. The delivery-retro agent reports across several tasks on what went to plan and what was unexpected, measured against the plans and the user's revisions.

General notes:

- Each role is responsible for committing its own contributions. A no-op is valid.
- An authoring role that meets something the plan does not settle chooses, records a `decision`, and carries on. Only the show-stoppers in Escalation stop it.
- Every authoring dispatch ends with at least one `decision` entry, or a `none` entry that names the plan lines every change traces to. A `none` entry is a claim the reviewer can prove false.
- Any action taken or implementation created that is not firmly rooted in the plan must be recorded as a decision. The reviewer raises an unrecorded decision as a must-fix issue.

## State

`scripts/next.sh` evaluates these tests in order and routes on the first that fails. Each test reads committed artefacts and git; none reads a stored stage. It prints one step for the runner: `approve`, `wait` for a revision that answers each blocker, `resume` an agent whose blockers a revision has answered, `dispatch` a role with the ids it must address, `halt`, or `ready`. Before the tests, it halts if the latest stage is `failed`, until the user runs `scripts/clear.sh`.

| Test | Derived from | When it fails |
| --- | --- | --- |
| approved | `plan.lockfile` matches the checksum of `plan.md` | Stop for the user's approval |
| unblocked | no blocker is open: every `question`, and every decision the reviewer escalated, is named in the `Refs` of a revision | Stop for the user's revision |
| resumed | the latest stage did not stop on a blocker | Resume the agent that raised the blockers |
| revised | an engineer stage has started since each approval that added a revision answering no blocker | Dispatch the engineer, with those revisions |
| tests ready (deferred) | acceptance tests are committed, and they fail at the base commit | Dispatch the test-engineer |
| implemented | an engineer stage has run | Dispatch the engineer |
| documented | no commit outside `docs/`, `**/README.md` and `.tasks/` since the technical-writer's last stage started | Dispatch the technical-writer, with its open must-fix issues |
| reviewed | a review has started since the latest approval, and the `sha` of the current review matches HEAD outside `.tasks/` | Dispatch the reviewer |
| passed | the current review says `pass`, and every `decision` has a `ruling` from the reviewer | Dispatch the owners of the open must-fix issues, or halt at the round cap |

When every test passes, the task is ready for the user. A re-approval resets nothing: the run always ends with a review against the plan as it stands, so a revision costs only the stages it needs. A revision that answers a blocker resumes the stage that raised it. Any other revision sends the engineer the revision, and the usual round follows. A round counts against the cap only after the latest approval, so a revision starts a new count.

## Artefacts

Each task gets a folder that holds all shared state, which each agent reads at session start.

```
.tasks/042-login-rate-limit/
    plan.md
    plan.lockfile       # single line containing the checksum of plan.md
    log.md              # append-only; written only by scripts/log.sh
    review.jsonl        # one line per review; written only by scripts/review.sh
    transitions.jsonl   # one line per stage; written only by hooks
scripts/check.sh        # the full suite, for every task
```

Artefact templates are stored in `.claude/templates/`

### Revisions

The user changes an approved plan by editing it in place, with the planner or by hand, in the task's worktree. A new Outcome line, a changed judged criterion or a widened scope goes in the section it belongs to, so the plan stays well-formed and agents keep citing lines such as `plan#outcome-4`. A changelog at the foot of the plan records each revision:

```
## Revisions

### r001
Refs: L-004
Adds Outcome 4: a user token shorter than 32 characters is refused.
```

`Refs` names the log entries or review issues the revision answers or responds to, such as a question, a decision or `I-003`. It is optional, because a revision can respond to something the user found in the code. A revision that names a blocker in `Refs` answers it. `scripts/approve.sh` refuses a re-approval that adds no revision, or whose `Refs` names an entry or issue that does not exist.

A revision has three entry points:

1. At the user's final review, when a decision or the code needs guidance.
2. At the round cap, when the reviewer keeps finding an issue the stages cannot fix.
3. At a blocker, when an agent trips an escalation trigger or the reviewer escalates a decision.

### log.md

`log.md` records every choice, question and verdict on the task. No agent edits it directly. `scripts/log.sh` is its only writer. The script assigns the id, stamps the time, and checks the required fields for the entry's type. An entry carries no commit: it reaches git in the commit of the role that wrote it, so `git blame log.md` gives the commit of each entry.

```
## L-007 · decision · engineer · 2026-11-25T14:02Z
Refs: plan#outcome-3
Where: apps/cart/config/runtime.exs:13
What: Trim whitespace on both variables, not just the token.
Why: Outcome 3 says "refuses an empty value"; a URL of only spaces is empty in effect.
Alternatives: trim the token only, the literal reading.
```

| Type | Required fields | Written by |
| --- | --- | --- |
| `observation` | What, Evidence | any role |
| `decision` | Refs (the plan line it goes beyond), Where, What, Why, Alternatives | authoring roles |
| `none` | Refs (the plan lines every change traces to) | authoring roles |
| `question` | Question, Options, Recommendation, Evidence | any role |
| `ruling` | Refs (a decision), Verdict (`accept` or `escalate`), Why (optional on `accept`) | reviewer |

The reviewer rules on every decision. An `accept` can be a one-liner. An `escalate` is a blocker, like a question: its Why says what the user must decide, and the pipeline waits for a revision that names the decision or the ruling in its `Refs`. The latest ruling on a decision wins.

An `observation` asks nothing of the pipeline. Any role records one, about something outside this task's work: an error in another contract, a flaky test, a check that should exist, two docs that disagree. Nothing closes it. The user reads it at review, and it may become a later task. An observation about the task's own work is a fault kept out of routing, so the reviewer raises it as an issue.

An entry that needs a response stays open until something later refers to it. A question, or an escalated decision, blocks the task until a revision names it. A decision with no ruling from the reviewer leaves the review incomplete. Nothing is ever edited to close it.

#### Writing to the log

An agent calls the script through Bash, with the entry's fields on stdin:

```
scripts/log.sh decision --role engineer --refs plan#outcome-3 --where apps/cart/config/runtime.exs:13 <<'EOF'
What: Trim whitespace on both variables, not just the token.
Why: Outcome 3 says "refuses an empty value"; a URL of only spaces is empty in effect.
Alternatives: trim the token only, the literal reading.
EOF
```

The script prints the new entry's id. If a required field is missing, it exits non-zero with the reason, and the agent corrects the entry and calls it again. When the options give every required field, as in `scripts/log.sh none --role engineer --refs plan#outcome-1`, the script reads nothing from stdin. After a `question` or an `escalate`, it tells the agent to stop and report `blocked`.

A subagent cannot carry its own environment, so the agent names its role with `--role`. The stop gate checks that claim: every new entry must carry the role the hook reports for the stopping agent. A PreToolUse hook denies Edit and Write on `log.md`, and the stop gate's prefix check catches a change made any other way.

#### Reading the log

An agent reads `log.md` at session start. As it grows, the script gives narrower views:

- `scripts/log.sh open` lists each blocker no revision names, and each decision without a ruling.
- `scripts/log.sh show L-007` prints one entry, every entry that refers to it, and every revision that names it.
- `scripts/log.sh stage-diff L-007` prints the diff of the stage that wrote the entry, from its `start_sha` to the commit that holds it. This is how the reviewer tests a `none` entry.

| Role | Reads |
| --- | --- |
| engineer | open issues it owns, revisions it is sent, and earlier decisions, so it stays consistent with them |
| technical-writer | decisions, as candidates for an ADR, and open issues it owns |
| reviewer | decisions to rule on, `none` entries to test, the plan's revisions, and the previous review's open issues |
| runner | nothing directly; `scripts/next.sh` reads the blockers |

The reviewer reads the diff before the log, so the engineer's reasoning does not anchor its judgement. Only its prompt can enforce this order.

### review.jsonl

`review.jsonl` holds one line per review, and the last line is the current review, which the runner routes on. The reviewer writes it only through `scripts/review.sh`, and a PreToolUse hook denies Edit and Write on it.

```json
{"sha": "a1b2c3d", "status": "fail", "at": "2026-11-25T15:10:00Z", "issues": [{"id": "I-003", "state": "open", "severity": "must-fix", "owner": "engineer", "criterion": "plan#outcome-2", "evidence": "apps/cart/lib/cart/router.ex:88 returns 500 for an empty body", "reproduce": "curl -X POST localhost:4000/v1/carts -d ''"}]}
```

An issue is a fault in this task's work. It names the criterion the work fails and the role that must fix it, either the engineer or the technical-writer. A `minor` issue is still a fault, just not one worth another round, so only `must-fix` issues route. Issues never reach the user unless the stages cannot fix them: the round cap halts the pipeline and lists them, and the PR summary lists the minor ones.

The reviewer passes the script the review's issues as a JSON array on stdin. An issue it carries forward gives its `id` and a `state` of `fixed` or `open`. A new issue gives every field but `id`, and the script assigns the next `I-NNN`.

```
scripts/review.sh write --sha a1b2c3d --status fail <<'EOF'
[{"id": "I-003", "state": "fixed"},
 {"severity": "must-fix", "owner": "engineer", "criterion": "scripts/check.sh", "evidence": "mix test: 2 failures", "reproduce": "scripts/check.sh"}]
EOF
```

The script refuses a review that drops an issue the previous review left open, a `sha` whose code differs from HEAD, or a status that disagrees with the issues: `fail` while a must-fix issue is open, `pass` otherwise, and `blocked` only while a blocker is open. A stage writes at most one review: a second call in the same stage replaces the uncommitted line. `scripts/review.sh open` lists the current review's open issues, and `scripts/review.sh show I-003` prints one issue's state in every review that holds it.

### transitions.jsonl

One line per stage, appended by hooks. It holds the facts the other artefacts cannot give: when a stage started, which session ran it, and what it cost.

```json
{"role": "engineer", "agent_id": "...", "start_sha": "a1b2c3d", "outcome": "done | blocked | failed", "plan_hash": "...", "at": "2026-11-25T14:02:00Z", "model": "...", "in": 0, "out": 0, "cache_read": 0, "cache_write": 0, "ms": 0}
```

The commit that adds a line ends the stage, so `start_sha` up to that commit is the stage's exact diff. A blocked stage's `agent_id` is how the runner resumes the agent that raised the blocker. A reviewer's line also records its review's `status` and how many must-fix issues are open, which is how `next.sh` counts failed rounds. A `failed` line carries the gate's last `reason`, and `scripts/clear.sh` appends a `cleared` line for the same role.

Each time a stop gate sends an agent back, the hook keeps a line naming the gate, such as `{"gate": "paths", "role": "engineer", ...}`, and writes it to `transitions.jsonl` just before the stage's line. A gate line has no `outcome`, so routing skips it.

When a stop is allowed, the SubagentStop hook commits the line itself:

1. Run the stop gates. If any gate rejects the stop, write no line.
2. Append the line.
3. If HEAD has moved past `start_sha`, the role has committed, so amend the line into that commit with `git commit --amend --no-edit --only <task>/transitions.jsonl`. A blocked stage commits `log.md` with the line, so its blocker is on record, and a blocked reviewer also commits `review.jsonl`. Only a `done` reviewer line records `must_fix`.
4. If HEAD has not moved, the stage changed nothing, so commit the line on its own.

`--only` limits the commit to the line, so the hook never sweeps up other changes. The amend changes the role's commit hash, but the agent has already stopped, so nothing refers to the old hash. No hook records where a stage starts. `start_sha` is worked out: it is the latest commit that recorded a stage or approved the plan. Each of those ends what came before it, so everything after it belongs to the stage now running. A boundary is recognised by its content, not its message. An approval changes only `plan.md` and `plan.lockfile`, adding `log.md` on the first approval, and the lockfile holds the plan's checksum. A stage's commit appends to `transitions.jsonl`, and the last line it appends records a stage that started at the previous boundary. Any other commit that touches these files stays inside the stage's diff, where the path gate sees it.

A resumed agent carries on the stage it blocked: its decision or `none` counts from the blocked stage's `start_sha`.

A stage must end with a clean working tree, so no role leaves its work for the next role to commit. The exception is a stage that stops on a blocker: its work in progress stays uncommitted, and the resumed agent finishes and commits it. If the runner cannot reach that agent, it dispatches the role afresh, and the brief tells the new agent to inspect the uncommitted work before anything else.

### scripts/check.sh

One project-wide script that runs the full suite, so each task meets the same checks. With the name of a section, such as `scripts/check.sh cart`, it runs only that part, which is how CI runs the sections in parallel. Each agent runs the suites that cover its own work as it goes. The reviewer runs the full suite at the end through `scripts/run-checks.sh`, which caches a pass for the code at HEAD, and its stop gate runs it again unless that cache already holds a pass: a failing suite is a must-fix issue, so the review cannot pass. Linking each Outcome line to a test is deferred until the repo has more substance; until then, the reviewer judges coverage. No role may change the script. A role that needs a new check records an `observation`, and the user adds it.

### Retro

Until the delivery-retro role exists, the retro is a query over the plans, logs, reviews and transitions of every task:

- decisions per task
- revisions per task, by entry point, and the decisions they respond to
- unrecorded decisions the reviewer caught, from the `criterion` of each issue in `review.jsonl`
- the plan lines that produced decisions; a plan that produces few is a candidate example plan
- tokens and time per role
- stop gate rejections per task, by gate and role

## Enforcement in Claude Code

Each role is a file in `.claude/agents/`, which defines the agent's skills, behaviours, and outputs. Each agent is granted access to the minimum amount of tooling required to function. Anything that requires enforcement is a hook or a script, not a prompt.

The hooks catch an agent's mistakes. With Bash on every role, they cannot stop an agent that sets out to work around them; the reviewer and the user catch anything deliberate.

Enforcement has three layers:

1. **Prevent**, with PreToolUse hooks, only what cannot be undone afterwards.
2. **Gate at stop**, with SubagentStop hooks, everything a command can check. Each role commits its own work, so the diff from a stage's `start_sha` holds everything that role did, whatever tool made the change.
3. **Judge**, through the reviewer, what no command can check: above all, a change that traces to neither the plan nor a logged decision.

| Rule | Hook | Scope | Action on failure |
| --- | --- | --- | --- |
| No irreversible action: no push, nothing sent outside the repo, no data deletion | PreToolUse on Bash | All | Exit 2: block, tell the agent to raise a question |
| No agent runs the user's scripts, `scripts/approve.sh` and `scripts/clear.sh` | PreToolUse on Bash | All, the planner included | Exit 2 |
| The runner makes no git write and writes nothing under `.tasks/` | PreToolUse on Bash | runner | Exit 2 |
| Each role changes only the paths its Writes list allows; no role changes `plan.md`, `plan.lockfile`, `transitions.jsonl`, `scripts/`, `.claude/`, `CLAUDE.md`, or an existing ADR beyond its Status line | SubagentStop, diff from `start_sha` | All | Exit 2 with the paths outside the role's list |
| No direct edit of `log.md`, `review.jsonl`, `transitions.jsonl` or `plan.lockfile`; no role but the planner edits `plan.md`; no agent edits `scripts/`, `.claude/` or `CLAUDE.md`, the rules the gates run | PreToolUse on Edit, Write | All | Exit 2: tell the agent to use `scripts/log.sh` or `scripts/review.sh`, or to record an observation |
| `log.md` and `review.jsonl` only grow, and each new log entry carries the stopping role | SubagentStop | All | Exit 2 |
| An authoring dispatch records a `decision` or a `none` | SubagentStop | Authoring roles | Exit 2 |
| Reviewer cannot pass a failing suite | SubagentStop | reviewer | Run `scripts/check.sh`, unless it has already passed for this code; if it fails, block unless the status is `fail` and an open must-fix issue has the criterion `scripts/check.sh` |
| Reviewer must leave a valid verdict on the current code, with a ruling on every decision | SubagentStop | reviewer | Check that the stage wrote one review, that it carries forward every open issue, that its `sha` matches HEAD, and that every decision has a ruling; exit 2 if any fails |
| Runner cannot end without an outcome | Stop | runner | Block unless `next.sh` reports the task ready, waiting for a revision, halted, or awaiting approval |
| Unsolved problems are raised as questions | Notification and Stop | runner | Desktop notification, "<NNN> <role>: <step>" with no body, naming the role whose stage led there and the step from `next.sh`, for example "002 engineer: wait L-014" |
| Each stage is recorded | SubagentStop | All | Never blocks. When a stop is allowed, SubagentStop appends one line to `transitions.jsonl`, with usage summed from the agent's transcript, and commits it (see transitions.jsonl); a resumed agent gets its own line |
| A stage ends with a clean working tree, unless it stops on a blocker | SubagentStop | All | Exit 2: tell the agent to commit its work |
| Acceptance tests are read-only after the test-engineer finishes (deferred) | SubagentStop, diff from `start_sha` | engineer, technical-writer, reviewer | Exit 2 |
| test-engineer cannot read the implementation (deferred) | PreToolUse on Read, Grep for source paths | test-engineer | Exit 2 |

A stop gate sends an agent back at most three times per dispatch, so a broken check cannot loop forever. After the third, it lets the agent stop, records the stage as `failed`, and `next.sh` halts the pipeline until the user fixes the cause and runs `scripts/clear.sh`. The round count comes from `transitions.jsonl`, from the latest approval on: after three failed rounds, the runner halts instead of retrying.

## Escalation triggers

An agent raises a `question` in `log.md` and returns `blocked` only when one of these happens:

- The work changes scope: it needs something `plan.md` lists as out of scope, or it would relax or extend `plan.md`.
- The work conflicts with the plan: two lines of `plan.md` conflict, or a test contradicts it.
- An action is irreversible: data deletion, a migration, anything pushed outside the repo.
- A new dependency or a public API change is needed and `plan.md` doesn't cover it.

Everything else, an ambiguous line of the plan included, is a decision: choose, record, carry on. The reviewer also blocks when it escalates a decision for the user to make. The runner halts when three rounds fail after the latest approval, or a role hits its retry cap.

The runner surfaces each blocker unedited. It can give its own recommendation in its message, but the user answers by revising the plan and re-approving it with `scripts/approve.sh`. Once a revision names every blocker, the runner resumes the agent that raised them, using the `agent_id` in `transitions.jsonl`, so the blocker costs no re-reading.

## Experiments

To test whether the team beats a single agent, run one or two tasks a second time with a single agent on the same locked plan, in a parallel worktree. Compare the decisions logged, the unrecorded decisions found, and the user's revisions at review.
