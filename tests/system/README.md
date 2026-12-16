# System tests

This folder holds a Gherkin suite that behave runs against a running stack. Each run starts a Compose project of its own, runs the features in it, and removes the project with its volumes when it exits. ADR-0037 records why.

## What the run needs

Docker with the Compose plugin. The runner is a container on the run's network, built from `Dockerfile`, so the host needs no Python. `run.sh` mounts the Docker socket at `/var/run/docker.sock` into the runner, so the Docker daemon must listen there. By default, a rootless daemon listens elsewhere.

## Run the suite

Run every command from the repository root.

- The whole suite: `tests/system/run.sh`
- One feature: `tests/system/run.sh features/checkout.feature`
- The scenarios with one tag: `tests/system/run.sh --tags=@016-outcome-7`
- The scenarios and their tags, without running a step: `tests/system/run.sh --dry-run`

`run.sh` passes every argument to behave, and a path is relative to this folder. It exits 0 when every scenario passes, except that a pending scenario must fail (rule 17). It exits non-zero when a scenario that is not pending fails, a pending scenario passes, or a step is undefined. The summary names each pending scenario that failed as expected, and each that passed, apart from the other scenarios, and counts the first kind as pending rather than failed. A dry run still builds the images and starts the run's project. Its summary can count a feature as failed although no step ran and the exit status is 0.

## Check the suite's own code

`tests/system/check-code.sh` runs ruff's lint, ruff's format check and the support layer's tests with pytest, in the runner's image. It exits non-zero when any of the three fails.

## What a run does

1. `run.sh` builds the tree's images with `docker compose build`, and the runner's image from `Dockerfile`.
2. It starts the run's project from `compose.yaml` and the `compose.yaml` in this folder. The run's project uses the tree's images, and Docker picks each of its host ports, so it does not contend with the tree's own project or change its containers.
3. It runs behave in the runner, which reaches each service by its Compose service name and container port.
4. It removes the run's project, its volumes, and every container a scenario started with `docker run`, whether the run passed, failed or was interrupted.

## Layout

- `features/*.feature`: one feature for each capability. A scenario tagged `@<task>-outcome-<n>` proves Outcome line `<n>` of task `<task>`, which `.tasks/<task>/plan.md` holds.
- `features/steps/`: the step modules, one for each domain (`cart.py`, `product.py`, `order.py`, `broker.py`), and `common.py`.
- `features/environment.py`: behave's hooks. Each calls into `support/`: `scenario.py` for what a scenario sets up, and `pending.py` for the `@pending` marker.
- `support/`: everything the steps call that is not a step, and its tests, `support/test_*.py`. `settings.py` holds the timeouts and the service addresses, `events.py` the payload types, `services.py` the containers a scenario starts, and `messages.py` the valid messages a scenario publishes, built from the examples in `contracts/events.md`.

## Conventions

Each scenario follows these rules. A reviewer cites one by its number.

What to test here:

1. Write a scenario for each business rule, and for each expectation of how the stack behaves in operation, even when it concerns only one service. Every such rule lives here as Given/When/Then, so the rules are in one place. Unit and integration tests live in their service, and may overlap with a scenario. Do not test configuration, topology or a service's internal mechanisms here.

A scenario must be able to fail:

2. Read strictly. Read a value that a check depends on by index or through a payload type, never with `.get()`, `getattr` or a default. If a key is legitimately optional, test for it explicitly and add a control (rule 5).
3. Compare exactly. Compare a status with one exact value, for example `checks.status(reply, 201)`, never with `ok`, a range or "not 200".
4. Compare wire formats as strings. An amount is the exact string, such as `"12.5000"`, never parsed to a float or a decimal. A UUID is lowercase.
5. Prove absence with a control. Show first that the value sought is not empty, and that the same probe sees something it should see. Use `checks.absent` for text and `expect_none_before` for messages. A quiet timeout alone proves nothing.
6. "One" means exactly one. Use `expect_one` or `expect_exactly`, which keep reading for the settle window. Use `wait_for` only when the count is not part of the claim.
7. Assert on what `poll` returns. It returns its last result on a timeout and does not fail.
8. Take an expected value from a contract example or a literal, never from the reply under test.
9. Never loosen an assertion, a value or a time window without a recorded decision (`scripts/log.sh decision`).

A scenario stands alone:

10. Each scenario, with its Background, creates the carts, messages, test queues and containers it reads, and rule 18 is the only exception. It passes when run alone, and relies on no other scenario or feature. A step that waits for a service to be ready changes nothing.
11. Observe events through a test queue. Do not consume from a service queue. A dead-letter queue has no consumer, so a scenario may read one.
12. Restore what you change. If a step changes something that other scenarios share, register a cleanup with `context.add_cleanup` first, so the change is undone even when the scenario fails.

Feature files read as behaviour:

13. Write one feature file for each capability, named after the behaviour.
14. Name interfaces, not values. A feature file may name a service, a queue, an exchange, a routing key, a status or an error code. A credential, a host name, a port number, a URL, a shell command or a wait belongs in step code or in `support/`. A time may appear only when it is the requirement.

Where code goes:

15. A step goes in the module for its domain in `features/steps/`, or in `common.py` if any domain uses it. A payload type that more than one feature reads goes in `support/events.py`. Timeouts and service addresses go in `support/settings.py`. Only `run.sh` names the run's project, its network and the images.

Tags:

16. A scenario carries the tag `@<task>-outcome-<n>` for each Outcome line it proves, for example `@007-outcome-2`. An Outcome line proved by unit tests needs no tag. When a later task changes the behaviour, remove each tag the scenario no longer proves.

Pending checks:

17. A scenario that asserts target behaviour that the stack does not yet meet carries the tag `@pending`. The run expects it to fail, and fails if it passes. It counts a failed step of any kind as the failure it expects, and does not check where or why the scenario fails, so confirm the reason when you add the tag. An undefined step still fails the run. The task whose change makes the scenario pass removes the tag in the same change. Never mark a scenario pending to hide a failure the task should fix.
18. The demo feature, `features/demo-flow.feature`, is the only feature that observes the stack rather than setting it up. It walks the flow through the APIs a buyer's client calls, publishes nothing, and writes nothing. It measures the change across the flow, and waits for earlier work to finish without causing any. Rules 10 and 12 bind every other feature in full.
