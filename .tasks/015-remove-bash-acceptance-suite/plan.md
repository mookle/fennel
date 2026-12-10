# Task: Remove the Bash acceptance suite

Delete the Bash suite in `tests/acceptance/`, which the behave suite in `tests/system/` replaced in task 014, and correct what still refers to it.

"The old suite" means the files in `tests/acceptance/`. "The run's project" means the Compose project that `tests/system/run.sh` starts for one run. "The tree's project" means the Compose project of the checkout, named after its folder (ADR-0035).

## Outcome
1. The folder `tests/acceptance/` does not exist.
2. `git grep -n 'tests/acceptance' -- . ':!.tasks' ':!docs/decisions'` prints nothing.
3. `tests/system/run.sh` exits 0, and reports no skipped scenario and no skipped step.
4. `tests/system/check-code.sh` exits 0.

## Judged criteria
- Each corrected reference in a README or a comment states what the code does now. It points to the feature that proves the behaviour, or describes the system tests, and does not mention that an old suite existed.
- The run's project name is simpler than before, or unchanged with a decision that says why. Either way, it meets the constraints in Facts.

## Out of scope
- Setting conventions for system tests, or cleaning up the existing ones. The next task does both (user, planning).
- Any change to a feature file, to a step module or to `tests/system/support/`, including renaming test data such as `acceptance-token`.
- Any new scenario, including one to replace an old check that task 014 dropped.
- Any change to `scripts/` or `.claude/`. The user makes these (Facts).
- Any change to ADR-0037, which names the old suite in its Context, or to an earlier task's folder under `.tasks/`.
- Any change to `compose.yaml` other than to its comments.

## Facts

### Files that refer to the old suite
- `apps/cart/README.md:71` names the old 007 file. `tests/system/features/checkout-publishes.feature` now proves that delivery.
- `apps/order/README.md:60` names the old `order-consumes-purchase-submitted` file. `tests/system/features/order-consumes-purchase-submitted.feature` now proves that delivery.
- `compose.yaml:19` and `:178` mention "the acceptance tests" in comments, which Outcome 2's search does not find. The system tests do not use the tree's host ports. `scripts/check.sh` does find `order-db`'s port at run time, for `mix test`. The system tests do read the broker as `dev`.
- `tests/system/run.sh:21` holds a comment about the `-acc-` prefix.
- `tests/system/README.md:33` says that a scenario which ports a check of `tests/acceptance/` carries the tag `@<task>-outcome-<n>`. The tag names the task and the Outcome line that the scenario proves. Reword the sentence to say so, and add no rule for future scenarios.

### The run's project name
- The name today is `<tree's project>-system-<seconds>-<pid>`. The constraint on the `-acc-` prefix ends with the old suite, so the engineer may simplify the name (user, planning).
- It must be a valid Compose project name, differ from the tree's project, and be unique to each run, including runs at the same time in different trees. `cleanup` in `run.sh` force-removes every container, network and volume that carries the name, so a clash would destroy another stack's data.

### Ownership and checks
- The user edits `scripts/check.sh`, to remove the line that runs `tests/acceptance/run.sh`, and `.claude/agents/engineer.md`, where lines 40 and 93 describe acceptance tests. The user does this in the worktree before the runner starts, and re-approves with a revision, because the engineer's stop gate rejects a change to those paths made after the latest approval (user, planning; `.claude/hooks/lib.sh`, `path_allowed`).
- No Outcome line needs a new automated test. The reviewer confirms 1 and 2 by command, and `scripts/check.sh` covers 3 and 4.
- The lint, build and shared-queue checks that task 014 dropped stay dropped (`.tasks/014-behave-acceptance-suite/plan.md`, Facts).
- Prose follows `docs/AUTHORING.md`.

## Revisions

### r001
- Pre-run user edits:`scripts/check.sh` no longer runs the old suite and `engineer.md` refers to `tests/system`.
