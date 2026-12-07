# Log

## L-001 · decision · engineer · 2026-12-07T17:05Z
Refs: plan#outcome-6
Where: tests/acceptance/each-tree-runs-its-own-stack.test.sh:200
What: Read "a host port of a Compose service as a literal" as a host address with a literal port (127.0.0.1:N or localhost:N, N other than 1), the pattern the Facts give. A default host port written as an expected value in an assertion (the SPECS table of the new test, 15672 in 006, 4001 and 54322 in 008, 4000 in 001) stays.
Why: The Judged criteria require 006 and 008 to prove the host port when it is the default, and Outcome 2 requires proving the old ports; both need the default numbers. The echo lines of 001 Outcome 5, 006 Outcome 3 and 008 Outcome 4 are reworded so no 127.0.0.1:N address remains.
Alternatives: forbid every default port number in tests/acceptance, which leaves Outcome 2 and the judged criterion unprovable, or read the defaults back out of compose.yaml, which makes the check prove nothing.

## L-002 · decision · engineer · 2026-12-07T17:05Z
Refs: plan#outcome-5, plan#judged-criteria
Where: tests/acceptance/001-cart-container.test.sh:106
What: Treat task 001's Outcome 5 ("docker compose port cart 4000 prints 127.0.0.1:4000") the same way as 006 Outcome 3 and 008 Outcome 4: prove the host IP and container port always, and the host port 4000 only when FENNEL_CART_HOST_PORT is unset. "Unset" is decided by `docker compose config --environment`, which covers the shell and .env, through a port_var_unset helper shared by 001, 006, 008 and the new test.
Why: The criterion names only 006 and 008, but 001 Outcome 5 also names an exact host port, and it cannot pass in a worktree with empty ports otherwise.
Alternatives: parse .env by hand; or always check the default by resolving the config with no .env, which proves the default even in a worktree but is not "only when it is the default".

## L-003 · decision · engineer · 2026-12-07T17:05Z
Refs: plan#outcome-2, plan#outcome-3, plan#outcome-4
Where: tests/acceptance/each-tree-runs-its-own-stack.test.sh:40
What: Prove Outcomes 2, 3 and 4 on the resolved config of a copy of compose.yaml in a temporary folder with no .env and the shell's port variables removed, and prove Outcome 4 at run time with `docker compose port` for every service of the tree's own running project, compared with the tree's config. The set case uses ports 20001 to 20006 in config only. Outcome 1 uses the same copy, in folders named fennel and 013-worktree-isolation, plus a check that the tree's project equals its folder name.
Why: Running a second project at set or default ports would need its own volumes and their removal afterwards, which the plan puts out of scope, and recreating the tree's stack on other ports from inside a test would move the developer's ports.
Alternatives: a throwaway project with its own name, ruled out above.

## L-004 · decision · engineer · 2026-12-07T17:05Z
Refs: plan#outcome-8
Where: tests/acceptance/run.sh:18
What: Name every docker run container "$PROJECT-acc-<task>-<case>-$$", and put it in a CONTAINERS array removed by a `trap cleanup EXIT`, including the redocly lint containers in 002 and 003, which had no name before. run.sh fails when a container whose name starts with "<project>-acc-" is left once every test has run. The new test also checks statically that each docker run line has --name, every -acc- name starts with $PROJECT, and each file with a docker run has the cleanup trap.
Why: Outcome 8 needs a check that holds for tests added later; only run.sh sees the end of every test, and the static check covers the name half.
Alternatives: watch `docker events` during the run, which cannot tell this tree's unnamed containers from another tree's.

## L-005 · decision · engineer · 2026-12-07T17:05Z
Refs: plan#outcome-12
Where: apps/order/config/config.exs:21
What: `System.get_env("FENNEL_ORDER_TEST_DSN", default)`: a set but empty value is used as is, so mix test fails to reach a database rather than falling back to port 54322.
Why: In a worktree a silent fallback would reach the main tree's order-db.
Alternatives: treat empty or whitespace as unset, as runtime.exs does for FENNEL_ORDER_DSN.

## L-006 · decision · engineer · 2026-12-07T17:05Z
Refs: plan#outcome-11, plan#outcome-9, plan#outcome-10
Where: tests/acceptance/run.sh:1
What: Proved Outcome 11 by hand without a second git checkout of the repository: an rsync of this tree (no .git, _build or deps) into a scratch folder named 013-parallel-copy, with `git init` and the same empty-ports .env. Both trees ran tests/acceptance/run.sh at the same time, and both passed (9 passed, 0 failed each). Then, with this tree's stack up and idle, the copy ran run.sh alone (pass) under `docker events`: this tree's containers kept the same ids, StartedAt, RestartCount 0 and status, its network id and its three volumes were unchanged, and the only events on its resources were its own Compose healthcheck execs. Outcome 9 was proved in this tree with default ports, through `COMPOSE_ENV_FILES=/dev/null tests/acceptance/run.sh` (9 passed, services on 8080, 54321, 4000, 4001, 54322 and 15672). Outcome 10 was proved with the .env (9 passed).
Why: The engineer role may not create another worktree or branch, and the main tree is not this task's to run in.
Alternatives: a second worktree, which the role forbids.

## L-007 · observation · engineer · 2026-12-07T17:05Z
What: The Outcome 11 proof left a stopped Compose project named 013-parallel-copy, with three volumes, a network and three built images (013-parallel-copy-cart, 013-parallel-copy-order, 013-parallel-copy-product), and its source copy under the session scratchpad. The bash guard blocks the engineer from removing a project's volumes, so the user removes them.
Evidence: `docker compose -p 013-parallel-copy ps -a` lists its stopped containers; `docker volume ls` lists its three volumes.

## L-008 · observation · engineer · 2026-12-07T17:05Z
What: Until scripts/check.sh sets FENNEL_ORDER_TEST_DSN, its `mix test` in apps/order in a worktree with empty ports reaches 127.0.0.1:54322, which is the main tree's order-db if that runs, or nothing.
Evidence: apps/order/config/config.exs:21; scripts/check.sh runs `env -u FENNEL_ORDER_DSN -u FENNEL_ORDER_PORT mix test` with no FENNEL_ORDER_TEST_DSN. The plan assigns that change to the user.

## L-009 · none · engineer · 2026-12-07T17:16Z
Refs: plan#r001, plan#facts

## L-010 · decision · technical-writer · 2026-12-07T17:17Z
Refs: plan#facts, L-005
Where: docs/decisions/0035-each-checkout-runs-its-own-compose-stack.md
What: Wrote ADR-0035 for the per-checkout Compose stack, and referred to it from the Deployment section of docs/ARCHITECTURE.md. In the service READMEs, added what a worktree must change in each host command that names a default port (goose, the product database tests, cart and order outside Docker).
Why: The choice binds every new published port, acceptance test and worktree, and the rejected alternatives are recorded only in the task plan. A command with a default port, run in a worktree, reaches the main tree's database or service, or nothing.
Alternatives: no ADR, leaving the comment in compose.yaml as the only explanation.

## L-011 · ruling · reviewer · 2026-12-07T17:21Z
Refs: L-001
Verdict: accept

## L-012 · ruling · reviewer · 2026-12-07T17:21Z
Refs: L-002
Verdict: accept

## L-013 · ruling · reviewer · 2026-12-07T17:21Z
Refs: L-003
Verdict: accept

## L-014 · ruling · reviewer · 2026-12-07T17:21Z
Refs: L-004
Verdict: accept

## L-015 · ruling · reviewer · 2026-12-07T17:21Z
Refs: L-005
Verdict: accept

## L-016 · ruling · reviewer · 2026-12-07T17:21Z
Refs: L-006
Verdict: accept

## L-017 · ruling · reviewer · 2026-12-07T17:21Z
Refs: L-010
Verdict: accept

## L-018 · question · reviewer · 2026-12-07T17:21Z
Refs: L-008
Question: scripts/check.sh fails in this worktree, and the stop gate will not let the review pass a failing suite. The fix is the scripts/check.sh change the plan's Facts assign to you (set FENNEL_ORDER_TEST_DSN for `mix test` in apps/order from `docker compose port order-db 5432`), and the plan puts that file out of the team's scope. How do you want to land it?
Options: (a) make the check.sh change on main and merge main into this branch, or commit it on this branch yourself, then re-run the review; (b) revise the plan so the engineer makes the check.sh change in this task; (c) accept that the review cannot pass until check.sh changes, and review the work by hand.
Recommendation: (a). The rest of the review is clean: every decision is accepted, every Outcome line has a test, and the judged criteria hold.
Evidence: `scripts/run-checks.sh` at dc27f6b fails at `env -u FENNEL_ORDER_DSN -u FENNEL_ORDER_PORT mix test` in apps/order, 5 of 19 tests with DBConnection.ConnectionError, because the test repo falls back to 127.0.0.1:54322 and this tree's order-db is on 127.0.0.1:32776 (.env sets the port variables empty). `FENNEL_ORDER_TEST_DSN="postgres://order:order@$(docker compose port order-db 5432)/order" bash scripts/check.sh` exits 0: cart 86 passed, order 19 passed, Go, lint, build, and tests/acceptance/run.sh 9 passed, 0 failed.

## L-019 · decision · technical-writer · 2026-12-07T17:33Z
Refs: plan#judged-criteria, plan#r002, L-010
Where: apps/cart/README.md
What: Added to the curl examples in the cart, order and product READMEs what a tree with other ports replaces. Left the other docs as they are after r002: scripts/check.sh now sets FENNEL_ORDER_TEST_DSN itself, and what apps/order/README.md says about a manual `mix test` still holds.
Why: In a worktree, a curl at a default port reaches the main tree's service, or nothing, and L-010 covered the other host commands but not these.
Alternatives: rely on the sentence about `docker compose port` under "Running the service".

## L-020 · ruling · reviewer · 2026-12-07T17:33Z
Refs: L-019
Verdict: accept
