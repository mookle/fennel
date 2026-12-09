# Task: A behave acceptance suite that runs on a throwaway stack

Build a Gherkin acceptance suite under `tests/system/`, run by behave, that ports the checks of the Bash suite in `tests/acceptance/`, and record the decision in ADR-0037. Each run starts a Compose project of its own, runs every feature in it, and removes it, so runs no longer share queue state with each other or with the tree's own stack. The Bash suite stays as it is and keeps running beside the new one. A later task removes it and sets the conventions for future tasks.

"The old suite" means the files in `tests/acceptance/`. "An old check" means an Outcome number that an old test file prints, such as `Outcome 4:` in `008-order-project.test.sh`. "The run's project" means the Compose project that `tests/system/run.sh` starts for one run. "The tree's project" means the Compose project of the checkout, named after its folder (ADR-0035).

## Outcome
1. `tests/system/run.sh`, run from the repository root, starts the run's project, runs every feature under `tests/system/features/` in it, and exits 0 when every scenario passes.
2. `tests/system/run.sh` exits non-zero when any scenario fails, or when any step is undefined.
3. `tests/system/run.sh` passes any arguments it is given on to behave, so `tests/system/run.sh features/<file>.feature` runs one feature, and `--tags` selects scenarios.
4. After `tests/system/run.sh` exits, whether the run passed, failed or was interrupted with Ctrl-C, no container, network or volume of the run's project remains, and no container a scenario started with `docker run` remains.
5. `tests/system/run.sh` passes while the tree's project is up on its default ports, and leaves each of its containers running with the same container id.
6. `tests/system/run.sh` passes while the tree's project is down, and leaves it down.
7. For every old check except those that Facts drops, at least one scenario carries the tag `@<task>-outcome-<n>`, with the task number that Facts gives for the file and the Outcome number the file prints. `tests/system/run.sh --dry-run` lists them.
8. A run reports no skipped scenario and no skipped step.
9. The scenarios for `@012-outcome-10` prove that a message rejected without requeue from `order.purchase.submitted` reaches its dead-letter queue, and that one rejected from `product.order.accepted` reaches its own. Neither is skipped because the queue has a consumer or holds messages.
10. When a scenario stops, restarts or reconfigures a Compose service of the run's project, that service is running and healthy when the scenario ends, whether the scenario passed or failed.
11. A step that asserts exactly one matching event fails when a second matching event arrives within the settle window. A test of the support layer proves this.
12. A step that waits for an event fails, naming the queue and the timeout, when no matching event arrives in time. A test of the support layer proves this.
13. Decoding a JSON body or an event's data into a payload type fails, naming the field, when the JSON lacks a field the type names. A test of the support layer proves this.
14. `tests/system/check-code.sh` runs ruff's lint, ruff's format check and the support layer's tests inside the runner's image, and exits 0 when all three pass and non-zero when any fails.
15. `tests/system/run.sh` and `tests/system/check-code.sh` need nothing on the host but Docker with the Compose plugin.
16. `tests/acceptance/run.sh` still passes, and no file under `tests/acceptance/` changes.
17. `docs/decisions/0037-<slug>.md` exists with Status Accepted, and `docs/decisions/README.md` has its index row.

## Judged criteria
- Each ported scenario proves what its old check proved, and no less. A merged or restated scenario may be stricter, but no assertion, value or timing window is loosened without a decision recorded against it.
- Step code follows the planning rules against a false pass: a value a check depends on is read with a strict index or through a payload type, never with `.get()` or a default. A status is compared exactly, never as `ok` or a range. A wire format, such as a money amount or a UUID, is compared as the exact string. A step that asserts something is absent first proves that the id it looks for is non-empty, and that the same probe sees a control it should see.
- No feature depends on state another feature leaves behind: each feature's scenarios create the carts, messages, queues and containers they read, and none relies on a feature running before it. This is judged by reading the code, not by running each feature alone (user, planning).
- Feature files read as behaviour. No credential, host name, port number, URL or shell command appears in a feature file. Those live in step code or in `support/`.
- Step modules in `features/steps/` are grouped by domain (cart, product, order, broker, stack) plus one common module. A payload type read by more than one feature lives in `support/events.py`.
- ADR-0037 records the choice of behave over godog, the throwaway stack per run over one per feature or the tree's own stack, and the runner as a container on the Compose network over a runner on the host. It gives the reasons from planning and the rejected alternatives, and it says that moving to one stack per feature changes only `run.sh`. It follows `docs/decisions/README.md` and `docs/AUTHORING.md`, and it doesn't set conventions for writing future scenarios.
- `tests/system/README.md` says how to run the suite, one feature, one tag and the code checks, and what the run needs on the host. It sets no conventions for future tasks.

## Out of scope
- Any change under `tests/acceptance/`, including its README and `run.sh`.
- Removing the old suite, setting conventions for writing future scenarios, or changing any role's instructions under `.claude/`. A later task does these.
- Any change to `scripts/check.sh`. The user adds its lines (Facts).
- Any change under `apps/`, `contracts/` or `rabbitmq/`, or to `compose.yaml`. The run's project gets what it needs from a Compose file under `tests/system/`.
- Any check the old suite doesn't make, such as the demo flow or new edge cases.
- Running scenarios or features in parallel, or a stack per feature.
- A CI workflow.
- A runner in any language but Python, or a test framework besides behave for the scenarios.

## Facts
- The runner is behave. Steps use `requests` for HTTP, `pika` for AMQP, and the Docker CLI with the Compose plugin for containers and services. The Python packages are pinned in `tests/system/requirements.txt`. ruff lints and formats the Python code, and the support layer's tests use pytest (user, planning).
- The suite lives in `tests/system/`. Its layout is `Dockerfile`, `requirements.txt`, `behave.ini`, a Compose file for the runner, `run.sh`, `check-code.sh`, `README.md`, `support/`, `features/environment.py`, `features/steps/` and `features/*.feature`, with one feature file per capability (user, planning).
- The runner is a container on the run's project network. It reaches services by Compose service name and container port, as a peer service does: `cart:4000`, `product:8080`, `order:4001`, `rabbitmq:5672` for AMQP, `rabbitmq:15672` for the management API, and `product-db:5432` and `order-db:5432` (`compose.yaml`). No step uses a host port, except the scenarios that check what a service publishes on the host (user, planning).
- Each run starts one throwaway stack and removes it with its volumes at the end. `run.sh` passes the run's project name, the network name and each image name to the runner in its environment, and no support or step code holds a project, network or image name as a literal. Then a later move to one stack per feature, or to a stack per tagged feature, changes only `run.sh` (user, planning).
- The run's project name must not start with `<tree's project>-acc-`, because the old `run.sh` reports any container with that prefix as left behind (`tests/acceptance/run.sh`).
- `run.sh` sets every `FENNEL_*_HOST_PORT` variable empty for the run's project, so Docker picks its host ports and the run never contends with the tree's project for the default ports (`compose.yaml`, ADR-0035).
- The run's project uses the images of the tree's project, which `run.sh` builds first with `docker compose build`, and it builds no images of its own (planning).
- The runner mounts the repository read-only, for the checks that read `compose.yaml` and `rabbitmq/definitions.json` or run `docker compose config`, and mounts the Docker socket, for the checks that start, stop or inspect containers.
- A scenario may stop, restart or reconfigure a Compose service of the run's project, as long as it restores the service before it ends, pass or fail (user, planning). behave runs scenarios one at a time, so no other scenario sees the change.
- A test queue is an exclusive, server-named queue that the runner declares over AMQP as `dev` and binds to the exchange it watches. The broker deletes it when the scenario's connection closes. The credentials and tokens are those in `compose.yaml` and its comment beside `rabbitmq`.
- A step that asserts "one" event asserts exactly one: after the first match, it keeps reading the queue for a settle window and fails on a second match. The settle window and the event timeout are each defined once, in `support/` (user, planning). The engineer picks their values and records them.
- Each scenario that ports an old check carries the tag `@<task>-outcome-<n>`, so references such as `plan#outcome-3` in task 007 still find their check. Where old checks prove the same behaviour, one scenario carries all their tags. Checks that differ only in their data become one Scenario Outline, such as each service refusing to start when a variable is unset, empty or only whitespace (user, planning).
- The task number of each old file: `001-cart-container` 001, `002-cart-facade-api` 002, `003-product-batchget-facade` 003, `004-cart-product-token` 004, `005-cart-calls-product-on-add` 005, `006-compose-rabbitmq` 006, `007-cart-publishes-on-checkout` 007, `008-order-project` 008, `order-consumes-purchase-submitted` 010, `product-consumes-order-accepted` 011, `broker-dead-letter-queues` 012, `each-tree-runs-its-own-stack` 013. A file that prints one Outcome number twice, such as Outcome 4 in the 013 file, gets one tag covering both. A line that covers a range, such as `Outcomes 3 to 10`, gets one tag per number.
- These old checks are dropped, not ported (user, planning): 002 Outcome 10 and 003 Outcome 11, because `scripts/check.sh` lints the contracts. 001 Outcome 1 and 008 Outcome 1, because `scripts/check.sh` runs `docker compose build`. 013 Outcomes 6, 7 and 8, because they are rules for the old suite's files. 013 Outcome 12, because it concerns `mix test`, not the system. 006 Outcome 13, and the part of 007 Outcome 2 about `product.order.accepted`, because they guard queues the old suite shared with other runs.
- The checks of the Compose configuration (004 Outcomes 1 to 4, 013 Outcomes 1 to 3, and the default host ports in 001 Outcome 5, 006 Outcome 3 and 008 Outcome 4) run `docker compose config` against the mounted repository. 001 Outcome 7 and 008 Outcome 12, which start part of the stack, are checked through the `depends_on` graph in that config, because the run's stack is already fully up (user, planning).
- The checks of start-up failures, reconnection, SIGTERM and log lines run containers and read logs through the Docker CLI in the runner, as the old files do with `docker run` and `docker compose logs`.
- The user adds two lines to `scripts/check.sh`, after the line that runs `tests/acceptance/run.sh`: `step tests/system/check-code.sh` and `step tests/system/run.sh` (user, planning).
- Main was green before this task, at `fbda242`: `scripts/check.sh` exited 0, and all 12 old files passed, with two skips in `broker-dead-letter-queues.test.sh` for the queues with consumers (planning run).
- The ADR is the next free number, 0037, and follows `docs/decisions/README.md`. Prose follows `docs/AUTHORING.md`.

## Revisions

### r001
- `scripts/check.sh` updated to run upcoming test suite changes.

### r002
Refs: L-017
- Rationale for choosing `behave` over `godog`: The test suite should be service agnostic, so having a preexisting Go service in the stack is not enough on its own. The test suite will be predominantly agent-authored, so a clean and (human) readable implementation is paramount. `behave` is noticeably less verbose than `godog` and requires less explicit boilerplate. The main cost is the loss of type-safety, which will result in a class of runtime errors that `godog` would have caught at compile-time. Provided the feedback loop of running the test suite does not become too large (> 3 mins or so) then this is accepted. 
- Rationale for choosing one stack per run vs one stack per feature. In either case, each feature will have isolation between runs. The trade-off is proof of isolation (no feature relies on another's state) vs execution time. Although not a strict test, isolation can be assessed simply through understanding the code. Ensuring isolation via teardown is not worth the ~30-60s cost per feature, per run. Importantly, reversing this decision is trivial should the calculus change.

### r003
Refs: L-001
- Add PyYAML as a test suite dependency, so the runner can read the examples in `contracts/*.openapi.yaml`.

### r004
Refs: I-003
- Outcomes 2 to 6, 10 and 14 need no automated test. They can be confirmed by hand at the review stage. 


