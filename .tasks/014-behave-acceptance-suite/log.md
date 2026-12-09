# Log

## L-001 · decision · engineer · 2026-12-08T13:20Z
Refs: plan#facts
Where: tests/system/requirements.txt:4
What: Add PyYAML 6.0.4 to the pinned packages, beside behave, requests, pika, ruff and pytest.
Why: The ported checks compare replies and messages with the SkuBatch, ShippingQuote, CartCreated and PurchaseSubmittedExample examples in contracts/*.openapi.yaml, as the old 003 and 007 files did, and the contracts are YAML. Reading the examples keeps them the single source, rather than copying values into step code.
Alternatives: Hardcode the example values in step code; parse the YAML with regular expressions, as the old 007 file did.

## L-002 · decision · engineer · 2026-12-08T13:20Z
Refs: plan#facts
Where: tests/system/run.sh:66
What: run.sh and check-code.sh build the runner's image with `docker build -t <tree>-system-runner tests/system`, outside any Compose project. The run's project builds nothing: run.sh starts it with --no-build, and tests/system/compose.yaml points product, cart and order at the tree's images.
Why: The plan says the run's project builds no images of its own and uses the tree's images. The runner's image still has to come from somewhere; one tag per tree lets both scripts share it and Docker's cache.
Alternatives: A build: key on the runner service, which would make the run's project build an image; a fixed tag shared by every tree, which two trees with different Dockerfiles would overwrite.

## L-003 · decision · engineer · 2026-12-08T13:20Z
Refs: plan#facts
Where: tests/system/compose.yaml:28
What: One Compose file, tests/system/compose.yaml, laid over compose.yaml for the run's project. It sets the images of product, cart and order, and defines the runner as a service in a profile, started with `docker compose run`. The runner mounts the repository read-only at the path it has on the host, and gets every FENNEL_*_HOST_PORT empty, the run's names and images, and PYTHONPATH in its environment.
Why: A Compose command the runner sends (stop, up --force-recreate, exec, logs, config) must resolve compose.yaml's relative bind mounts, such as ./rabbitmq/definitions.json, to the same host paths as run.sh does, and must leave the host ports to Docker. The same path also lets `docker compose config` in the mounted repository name the tree's project, for 013 Outcome 1.
Alternatives: Mount the repository at a fixed path such as /repo, which breaks the relative bind mounts for any Compose command the runner sends; a second Compose file just for the runner.

## L-004 · decision · engineer · 2026-12-08T13:20Z
Refs: plan#facts
Where: tests/system/support/settings.py:10
What: EVENT_TIMEOUT is 30 seconds and SETTLE_WINDOW is 3 seconds. A log line that must appear exactly once is held to the same settle window. Where the old file took a message at once after a publish the broker had confirmed (006 Outcomes 7 and 8, 012 Outcome 9, 007 Outcomes 1 and 2), the step now waits up to EVENT_TIMEOUT for it; where the old file named its own window (012 Outcome 10: 10 seconds, 011 Outcome 4: 15 seconds), the step keeps that window.
Why: 30 seconds is the longest wait the old files gave an event (010), and 3 seconds is the longest settle the old files used (011; 010 used 2), so no exactly-one check gets a shorter window. A publish with confirms returns once the message is in every queue, so the wait ends at the first read in practice; one timeout keeps the rule that it is defined once.
Alternatives: A separate immediate-read step for each publish-then-take check; 2 seconds of settle, as in 010.

## L-005 · decision · engineer · 2026-12-08T13:20Z
Refs: plan#outcome-7
Where: tests/system/features/steps/cart.py:281
What: 005 Outcome 14 checks that a cart container on Docker's default network passes cart's Compose healthcheck, run in the container with docker exec, within 60 seconds, and that a probe from inside it cannot open product:8080 while the same probe opens its own port 4000. The old file also sent GET /healthz from the host.
Why: The runner is on the run's network and cannot reach a container on the default network, and the plan forbids host ports outside the published-port checks. cart's healthcheck is itself GET /healthz with a 200, so the exec proves the same reply.
Alternatives: Create a network for the scenario and connect the runner to it, which needs the runner's own container id; publish the container's port on the host.

## L-006 · decision · engineer · 2026-12-08T13:20Z
Refs: plan#outcome-7, plan#outcome-8
Where: tests/system/features/order-consumes-purchase-submitted.feature:43
What: 010 Outcomes 11 and 14 and 011 Outcome 3 printed a line and pointed at unit tests, and checked nothing on the stack. Their scenarios now check what the stack shows: for 010 Outcome 11 and 011 Outcome 3, the service queue holds no ready or unacknowledged message once the valid message is handled; for 010 Outcome 14, a test queue bound with order.accepted that refuses every message (x-max-length 0, x-overflow reject-publish) makes the broker nack order's publish, and order's log then names the purchase_id on at least 2 lines, because the broker delivers the message again. Deleting that queue ends the scenario, which then waits up to 60 seconds for order.purchase.submitted to drain.
Why: Outcome 7 needs a scenario with each tag, and Outcome 8 forbids a skipped one, so each needs a check that can fail. A check of the stack proves more than a printed line, and the refusing queue is the scenario's own, so no policy or service changes.
Alternatives: A scenario whose only step passes, which proves nothing; adding a broker policy on product.order.accepted, which reconfigures the broker. The 5-second confirm timeout in 010 Outcome 14 is not exercised: the running broker cannot be made to withhold a confirm.

## L-007 · decision · engineer · 2026-12-08T13:20Z
Refs: plan#outcome-9
Where: tests/system/features/steps/broker.py:258
What: For 012 Outcome 10, the scenario stops the consuming service (order or product) with `docker compose stop`, waits until rabbitmqctl lists no consumer on the queue, purges the service queue, publishes a marked message, takes it with basic_get and rejects it without requeue, and expects it once, within 10 seconds, in a test queue bound to fennel.dead-letter. A cleanup brings the service back up with `docker compose up -d --wait` and checks it runs, and is healthy where it has a healthcheck.
Why: Outcome 9 forbids skipping because the queue has a consumer or holds messages. The run's stack belongs to the run, so emptying the queue is safe, and it means the scenario's message is the only one it can take.
Alternatives: Reject every message ahead of the marked one, which dead-letters other scenarios' leftovers into the same test queue.

## L-008 · decision · engineer · 2026-12-08T13:20Z
Refs: plan#outcome-7
Where: tests/system/features/dead-letter-queues.feature:68
What: 012 Outcome 11 is its own scenario: it recreates rabbitmq with `docker compose up -d --force-recreate --wait`, then checks lines 1 to 8 again for both service queues. Lines 1 to 8 also have scenarios of their own, which run on the broker as the run started it.
Why: Each scenario then stands alone, and none depends on the recreate having run first. The broker's first start in the run's project loads the same definitions file.
Alternatives: Recreate the broker in the feature's Background, which restarts it before every scenario.

## L-009 · decision · engineer · 2026-12-08T13:20Z
Refs: plan#outcome-4
Where: tests/system/support/docker.py:180
What: A container a scenario starts with docker run is named <hint>-<12 hex digits> and carries the label fennel.system.run=<run's project>. The scenario removes it, with its anonymous volumes, in a cleanup, and run.sh removes any container with the label, and any container, network or volume with the run's Compose project label, when it exits.
Why: Other containers reach these containers by name, and a name of the run's project plus a hint passed 63 characters, the limit of a DNS label (the first run failed on it). The label, not the name, ties a container to its run.
Alternatives: The old suite's <project>-acc-<task>- names, which are too long on the run's network and are the prefix the old run.sh reports as left behind.

## L-010 · decision · engineer · 2026-12-08T13:20Z
Refs: plan#judged-criteria
Where: tests/system/features/steps/stack.py:48
What: Some ported checks are stricter than the old ones. Every refusal-to-start check rejects docker run's own exit codes 125 to 127, as only 004 did before. 002 Outcome 7 checks the Content-Type of all seven replies the old file made, and 003 Outcome 4's 100 copies also returns the SkuBatch example. 010 Outcome 17 waits for both order.accepted of each of the 6 messages, not only those the container consumed. 010 Outcome 13 is two scenarios, one for each bad message, and the message of another type proves it publishes nothing against a valid message published after it. 007 Outcome 18 proves no publish by a later checkout reaching the test queue as its only message.
Why: The judged criteria allow a stricter scenario. Each absence check needs a control the same probe sees.
Alternatives: Port each check at exactly its old strength.

## L-011 · decision · engineer · 2026-12-08T13:20Z
Refs: plan#facts
Where: tests/system/support/config.py:33
What: The default-port checks (001 Outcome 5, 006 Outcome 3, 008 Outcome 4, 013 Outcome 2) and 013's set and empty cases run `docker compose config` on a copy of compose.yaml in a temporary folder, with no .env and the six port variables taken out of the environment, as the old 013 file did. The checks of the tree's settings (004, cart and order URLs and tokens) run it in the mounted repository.
Why: The worktree's .env, and run.sh's environment, set the port variables empty, so the repository's own config would never show the defaults.
Alternatives: Check the defaults only when the variables happen to be unset, as the old 001, 006 and 008 files did, which never checks them in a worktree.

## L-012 · decision · engineer · 2026-12-08T13:20Z
Refs: plan#facts
Where: tests/system/features/steps/broker.py:206
What: The step code avoids .get() and defaults with explicit membership tests, and ruff runs with its default rules and no config file. Where ruff's SIM401 would rewrite a membership test as .get(), the code compares the fields as a dict instead.
Why: The plan's rules against a false pass forbid .get() and defaults on a value a check depends on, and the plan's layout names no ruff config file.
Alternatives: A ruff.toml that ignores SIM401, a file the plan's layout does not list.

## L-013 · observation · engineer · 2026-12-08T13:20Z
What: Outcome 17 asks for docs/decisions/0037-<slug>.md and its index row, but the engineer may not write docs/ (.claude/hooks/lib.sh path_allowed). This stage leaves the ADR to the technical writer. It wrote tests/system/README.md, which tests/* allows.
Evidence: .claude/hooks/lib.sh:327-333 allows the engineer apps/, tests/, contracts/, rabbitmq/ and root files; the technical-writer branch allows docs/.

## L-014 · observation · engineer · 2026-12-08T13:20Z
What: The runner mounts the Docker socket at /var/run/docker.sock. A host whose Docker daemon listens elsewhere, such as rootless Docker or a DOCKER_HOST setting, would need run.sh to mount that socket instead.
Evidence: tests/system/compose.yaml, the runner's volumes.

## L-015 · observation · engineer · 2026-12-08T13:28Z
What: Correction to this stage's own entries: ruff format moved lines after the Where fields of L-004 to L-012 were written. The lines to read are settings.py:11 (L-004), features/steps/cart.py:333 (L-005), order-consumes-purchase-submitted.feature:61 (L-006), features/steps/broker.py:239 (L-007), dead-letter-queues.feature:69 (L-008), support/docker.py:164 (L-009), features/steps/stack.py:76 (L-010), support/config.py:44 (L-011), and features/steps/stack.py:261 (L-012), all under tests/system/.
Evidence: grep -n of each named function or line in tests/system after the final format.

## L-016 · decision · technical-writer · 2026-12-08T13:29Z
Refs: plan#judged-criteria, L-014
Where: tests/system/README.md:7
What: Corrected tests/system/README.md. It now names the Docker socket path as a host requirement, says a dry run exits 0 although its summary can count a feature as failed, and narrows "never touches the tree's own project" to ports and containers. No other live doc changes: the references to tests/acceptance/ in the cart and order READMEs stay true while the old suite runs.
Why: The plan asks the README to say what the run needs on the host (L-014). A behave dry run in the runner's image exited 0, for all features and for each one alone, where the README said it could exit non-zero. run.sh rebuilds the tree's images, so it does touch the tree's project in part.
Alternatives: Point the cart and order READMEs at the new features too, which a later task would do when it removes the old suite.

## L-017 · question · technical-writer · 2026-12-08T13:29Z
Question: What are the reasons for behave over godog, and for one stack per run over one stack per feature? The plan's judged criteria say ADR-0037 "gives the reasons from planning", but neither plan.md nor log.md records a reason for these two choices.
Options: (a) A revision states both reasons, with any rejected alternative the ADR should name. (b) A revision says ADR-0037 records these two choices without a reason.
Recommendation: (a). The substance of an ADR is immutable once committed, so ADR-0037 is not written until this is answered, and Outcome 17 is not yet met.
Evidence: plan.md judged criteria (ADR-0037 line); Facts say only "The runner is behave"; Out of scope excludes a stack per feature and any runner language but Python without saying why. The other reasons are recorded: a run shares no queue state with other runs or the tree's stack (plan intro), and the runner in a container reaches services as a peer does (Facts) and needs only Docker on the host (Outcome 15).

## L-018 · decision · technical-writer · 2026-12-08T16:07Z
Refs: L-017, L-014
Where: docs/decisions/0037-system-tests-run-behave-on-a-throwaway-stack.md:35
What: ADR-0037 takes its reasons from r002 and the plan, and adds two consequences read from the code: nothing in a run detects a feature that relies on another's state, and the runner's Docker socket mount gives the suite control of the host's Docker daemon.
Why: Both are costs of the chosen design that a maintainer would want to know. The first follows from r002's trade-off, and the second from the mount in tests/system/compose.yaml.
Alternatives: Record only the cost that r002 names, the loss of type safety.

## L-019 · ruling · reviewer · 2026-12-08T16:20Z
Refs: L-002
Verdict: accept

## L-020 · ruling · reviewer · 2026-12-08T16:20Z
Refs: L-003
Verdict: accept

## L-021 · ruling · reviewer · 2026-12-08T16:20Z
Refs: L-004
Verdict: accept

## L-022 · ruling · reviewer · 2026-12-08T16:20Z
Refs: L-005
Verdict: accept

## L-023 · ruling · reviewer · 2026-12-08T16:20Z
Refs: L-006
Verdict: accept

## L-024 · ruling · reviewer · 2026-12-08T16:20Z
Refs: L-007
Verdict: accept

## L-025 · ruling · reviewer · 2026-12-08T16:20Z
Refs: L-008
Verdict: accept

## L-026 · ruling · reviewer · 2026-12-08T16:20Z
Refs: L-009
Verdict: accept

## L-027 · ruling · reviewer · 2026-12-08T16:20Z
Refs: L-010
Verdict: accept

## L-028 · ruling · reviewer · 2026-12-08T16:20Z
Refs: L-011
Verdict: accept

## L-029 · ruling · reviewer · 2026-12-08T16:20Z
Refs: L-012
Verdict: accept

## L-030 · ruling · reviewer · 2026-12-08T16:20Z
Refs: L-016
Verdict: accept

## L-031 · ruling · reviewer · 2026-12-08T16:20Z
Refs: L-018
Verdict: accept

## L-032 · ruling · reviewer · 2026-12-08T16:20Z
Refs: L-001
Verdict: escalate
Why: PyYAML is a new dependency the plan does not cover. The plan's Facts name behave, requests, pika, ruff and pytest as the suite's Python packages. The steps use PyYAML to read the examples in contracts/*.openapi.yaml, so the ported 003 and 007 checks compare against the contract rather than copied values. The user decides whether to add PyYAML to the plan's packages, or to have the steps read the examples another way (copied values, or the old 007 file's line matching).

## L-033 · observation · reviewer · 2026-12-08T16:20Z
What: A container that a scenario starts with docker run from the tree's product, cart or order image carries the tree's Compose labels, com.docker.compose.project=<tree's project> and com.docker.compose.service=<service>, because `docker compose build` bakes them into the image. This predates the task: the old suite's docker run containers carry them too. A Compose command on the tree's project that lists containers by label could see such a container during a run.
Evidence: docker image inspect 014-behave-acceptance-suite-order shows {"com.docker.compose.project":"014-behave-acceptance-suite","com.docker.compose.service":"order",...}; during a run, docker ps --filter label=fennel.system.run listed order-d06961ffd588 with com.docker.compose.project=014-behave-acceptance-suite.

## L-034 · ruling · reviewer · 2026-12-08T16:48Z
Refs: L-001
Verdict: accept

## L-035 · decision · engineer · 2026-12-08T16:50Z
Refs: plan#judged-criteria, I-002
Where: tests/system/support/config.py:91
What: The absence checks of dependencies (001 Outcome 7, 004 Outcome 4) first call config.dependency_control, which fails unless the same probe reads order's dependency on order-db from the same resolved config. depends_on still reads a missing depends_on key as no dependency, because the resolved config omits the key for a service that depends on nothing. support/test_config.py proves the control fails on a config where the probe misses it.
Why: The judged criteria ask an absence check to prove the same probe sees a control; order on order-db is the dependency compose.yaml declares that I-002 names. 008 Outcome 12's step needs no extra control, as it asserts order's dependency on order-db with the same probe.
Alternatives: Make depends_on raise on a missing key, which would fail cart, whose resolved config has no depends_on; use product on product-db as the control.

## L-036 · decision · engineer · 2026-12-08T16:50Z
Refs: plan#judged-criteria, I-001, r004
Where: tests/system/features/each-checkout-runs-its-own-stack.feature:27
What: The 013 Outcome 4 step that named `docker compose port` now reads "the stack publishes the container port of every service on loopback"; the step code is unchanged. r004 settles I-003: Outcomes 2 to 6, 10 and 14 get no automated test, so this stage adds none.
Why: The judged criteria keep shell commands out of feature files. The wording avoids "each service's", which the existing "{service}'s container port" pattern would also match.
Alternatives: "for each service, the stack publishes its container port on loopback", which reads the same but is longer.

## L-037 · none · technical-writer · 2026-12-08T16:50Z
Refs: L-035, L-036

## L-038 · ruling · reviewer · 2026-12-08T16:57Z
Refs: L-035
Verdict: accept

## L-039 · ruling · reviewer · 2026-12-08T16:57Z
Refs: L-036
Verdict: accept
