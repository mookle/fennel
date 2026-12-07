# Log

## L-001 · decision · engineer · 2026-12-07T18:03Z
Refs: plan#outcome-5
Where: rabbitmq/definitions.json:120
What: Name each policy `dead-letter.<queue>` and set `apply-to` to `queues`, priority 0.
Why: The plan fixes the pattern and the keys but not the policy's name or scope. A name distinct from the dead-letter queue's own name avoids reading the policy as one that applies to `<queue>.dead-letter`. The anchored pattern already confines each policy to one queue, so `queues` (classic and quorum) needs no narrower scope.
Alternatives: name the policy after the queue alone; `apply-to` `quorum_queues`.

## L-002 · decision · engineer · 2026-12-07T18:03Z
Refs: plan#outcome-9
Where: tests/acceptance/broker-dead-letter-queues.test.sh:250
What: Leave the line 9 copies in the dead-letter queues, as the plan accepts for line 10. Each run adds one message to each dead-letter queue for line 9 and one for line 10.
Why: Publishing to `fennel.dead-letter` with a service queue's name also routes to that queue's dead-letter queue. Taking it back would mean taking from the head of a queue that may hold real dead messages, which is close to purging, and the plan rules purging out.
Alternatives: take the head messages off the dead-letter queue when it was empty at setup.

## L-003 · decision · engineer · 2026-12-07T18:03Z
Refs: plan#outcome-10
Where: tests/acceptance/broker-dead-letter-queues.test.sh:300
What: Line 10 fails, and rejects nothing, when the service queue holds a message at setup, and is skipped only when the queue has a consumer. The test reads consumers and messages through rabbitmqctl, as task 006's test does, not the management API.
Why: Getting from a non-empty queue would reject and dead-letter a message the test didn't publish. The management API's counts and `effective_policy_definition` lag a few seconds behind the broker after a restart (seen: `effective_policy_definition` null just after the recreate), so the test also waits up to 30 seconds for the policy to show before lines 5 and 6.
Alternatives: skip line 10 on a non-empty queue; read the counts from the management API.

## L-004 · decision · engineer · 2026-12-07T18:03Z
Refs: plan#outcome-9
Where: tests/acceptance/broker-dead-letter-queues.test.sh:99
What: Test queues are durable classic queues named `<marker>.<routing key>`, deleted by the EXIT trap.
Why: RabbitMQ 4 refuses a non-durable, non-exclusive queue (`transient_nonexcl_queues` is deprecated and denied by default), and the management API cannot declare an exclusive one. The marker prefix keeps the anchored policy patterns off them.
Alternatives: none workable over the management API.

## L-005 · decision · engineer · 2026-12-07T18:03Z
Refs: judged#compose-comments
Where: compose.yaml:182
What: The rabbitmq comment in compose.yaml also says to run `docker compose up -d --force-recreate rabbitmq` to load a changed definitions file.
Why: The Facts note that Compose doesn't recreate the container when a bind-mounted file changes; without the hint a developer's running broker keeps the old topology after this change lands.
Alternatives: leave the hint out, mentioning only what the broker loads.

## L-006 · observation · engineer · 2026-12-07T18:03Z
What: Line 11 was proved by hand on a volume holding task 006's topology, not only by the test.
Evidence: Started rabbitmq with an override mounting `git show HEAD:rabbitmq/definitions.json` (no policies, no dead-letter queues; `rabbitmqctl list_policies` empty), then ran the new test without the override; lines 1 to 8 passed after the recreate. In a run where the volume already has the new topology, the test's recreate cannot prove the upgrade path by itself.

## L-007 · observation · engineer · 2026-12-07T18:03Z
What: Each run of tests/acceptance/broker-dead-letter-queues.test.sh leaves two messages in each dead-letter queue, and nothing removes them, so they accumulate in the rabbitmq-data volume.
Evidence: After one run, `rabbitmqctl list_queues` shows 2 messages in order.purchase.submitted.dead-letter and in product.order.accepted.dead-letter. The plan accepts the copy for line 10; a later task with a replay or cleanup tool could address it.

## L-008 · decision · technical-writer · 2026-12-07T18:04Z
Refs: plan#judged-criteria
Where: docs/decisions/0036-each-service-queue-has-its-own-dead-letter-queue.md
What: Numbered the new ADR 0036, not 0035 as the plan's judged criteria say. Everything else the criteria ask of it is unchanged.
Why: ADR-0035 already exists on main ("Each checkout runs its own Compose stack", task 013). docs/decisions/README.md says to take the next free number, and an existing ADR's substance is immutable, so the plan's number cannot be used.
Alternatives: stop with a question to have the plan revised; the number is a label and only one value is possible, so the work does not depend on the answer.

## L-009 · decision · technical-writer · 2026-12-07T18:04Z
Refs: plan#judged-criteria, plan#out-of-scope
Where: docs/ARCHITECTURE.md
What: Outside the ADR and its index row, changed only the RabbitMQ bullet in docs/ARCHITECTURE.md, to say "exchanges" and cite ADR-0036. Left the service docs and service READMEs alone.
Why: That bullet named a single exchange. No consumer exists in this diff, so no service has new behaviour to describe, and contracts/events.md already holds the rule that consumers follow.
Alternatives: add the reject-without-requeue rule to docs/services/order.md and docs/services/product.md, which would restate contracts/events.md.

## L-010 · ruling · reviewer · 2026-12-07T18:08Z
Refs: L-001
Verdict: accept

## L-011 · ruling · reviewer · 2026-12-07T18:08Z
Refs: L-002
Verdict: accept

## L-012 · ruling · reviewer · 2026-12-07T18:08Z
Refs: L-003
Verdict: accept

## L-013 · ruling · reviewer · 2026-12-07T18:08Z
Refs: L-004
Verdict: accept

## L-014 · ruling · reviewer · 2026-12-07T18:08Z
Refs: L-005
Verdict: accept

## L-015 · ruling · reviewer · 2026-12-07T18:08Z
Refs: L-008
Verdict: accept

## L-016 · ruling · reviewer · 2026-12-07T18:08Z
Refs: L-009
Verdict: accept
