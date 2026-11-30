# Log

## L-001 · observation · engineer · 2026-11-30T16:09Z
What: The RabbitMQ bullet under Deployment in docs/ARCHITECTURE.md says the broker "arrives with `cart` and `order`". It now arrives before `order` exists, so the timing clause is stale; the rest is accurate. docs/ is outside the engineer's write area, so it is left for the technical writer (judged criterion 3).
Evidence: docs/ARCHITECTURE.md:106; compose.yaml now has the rabbitmq service while apps/order does not exist.

## L-002 · decision · engineer · 2026-11-30T16:09Z
Refs: plan#outcome-12
Where: rabbitmq/definitions.json:34
What: Give dev configure, write and read .* on the vhost, as the service users have.
Why: The management API refuses to publish to an exchange or get from a queue for a user without vhost permissions, and the acceptance test does both as dev (Facts: dev is the operator user for the acceptance test). Outcome 12 names only dev's tag and password.
Alternatives: no permissions for dev, which breaks lines 7, 8 and 13 through the management API.

## L-003 · decision · engineer · 2026-11-30T16:09Z
Refs: plan#facts
Where: compose.yaml:96
What: Passwords are <user>-password (cart-password, order-password, product-password, dev-password); the definitions file holds sha256 hashes from rabbitmqctl hash_password, and the acceptance test hard-codes the plaintext, citing the compose.yaml comment.
Why: Facts say passwords are local-only, plaintext in a compose.yaml comment, hash allowed in the definitions file. The naming mirrors cart-token and dev-token.
Alternatives: plaintext in definitions (the import format takes only hashes); parsing the comment in the test (brittle).

## L-004 · decision · engineer · 2026-11-30T16:09Z
Refs: plan#outcome-1, plan#facts
Where: compose.yaml:113
What: Mount rabbitmq.conf as /etc/rabbitmq/conf.d/20-fennel.conf and definitions.json as a single file, rather than mounting rabbitmq/ over /etc/rabbitmq; healthcheck is rabbitmq-diagnostics check_port_connectivity.
Why: Mounting the directory would hide the image's enabled_plugins (the management plugin) and conf.d/10-defaults.conf. check_port_connectivity passes only once boot, which includes the definitions import, has finished and listeners accept connections.
Alternatives: mount the directory and copy enabled_plugins into rabbitmq/; healthcheck with ping, which passes before listeners are up.

## L-005 · decision · technical-writer · 2026-11-30T16:31Z
Refs: plan#facts, plan#judged-criteria, L-001
Where: docs/decisions/0034-broker-topology-from-definitions-file.md
What: Write ADR-0034 for the broker topology: loaded from a definitions file and declared by no service, with one durable topic exchange and one quorum queue per event, named after the event. Leave per-service broker users and their .* permissions without an ADR. In docs/ARCHITECTURE.md, reword the RabbitMQ Deployment bullet and add rabbitmq/ to the monorepo tree.
Why: The topology binds how cart (roadmap item 9) and order (item 11) connect, which meets the ADR bar. The permissions are provisional (plan Facts), so an immutable record is premature, and compose.yaml explains the users. L-001 names the stale timing clause. The tree omitted the new directory. The ADR states only reasons and effects that the plan, the diff or queue semantics support.
Alternatives: no ADR, with events.md as the only record; a second ADR for broker users.

## L-006 · observation · technical-writer · 2026-11-30T16:31Z
What: plan.md attributes three topology choices to the user at planning but records no reason for them: a definitions file rather than declaration by services, a topic exchange rather than another exchange type, and queues named after the event rather than the consumer. ADR-0034 records the choices and gives no rationale or rejected alternatives for them.
Evidence: .tasks/006-compose-rabbitmq/plan.md Facts, first three bullets; rabbitmq/definitions.json; docs/decisions/0034-broker-topology-from-definitions-file.md

## L-007 · ruling · reviewer · 2026-11-30T16:32Z
Refs: L-002
Verdict: accept

## L-008 · ruling · reviewer · 2026-11-30T16:32Z
Refs: L-003
Verdict: accept

## L-009 · ruling · reviewer · 2026-11-30T16:32Z
Refs: L-004
Verdict: accept

## L-010 · ruling · reviewer · 2026-11-30T16:32Z
Refs: L-005
Verdict: escalate
Why: ADR-0034 is warranted (CLAUDE.md, every big decision gets an ADR), but it records three topology choices with no reason and no rejected alternative, because plan.md gives none (L-006): a definitions file rather than declaration by the services, a topic exchange rather than another type, and queues named after the event rather than the consumer. docs/decisions/README.md says the ADRs hold the reasoning and the rejected alternatives, and an accepted ADR's substance is immutable. The user decides: supply the reasons and rejected alternatives in a plan revision so ADR-0034 can record them, or keep ADR-0034 as written without them.

## L-011 · decision · engineer · 2026-11-30T16:49Z
Refs: plan#outcome-5, plan#outcome-6, plan#outcome-7, plan#outcome-8, I-002, I-003
Where: tests/acceptance/006-compose-rabbitmq.test.sh:18
What: Rename the queues to order.purchase.submitted and product.order.accepted in rabbitmq/definitions.json, pair each routing key with its queue in the acceptance test (ROUTES), and reword the topology paragraph in contracts/events.md to the <consumer>.<event> rule. On the local broker, restart rabbitmq so it imports the revised definitions, then drain and delete the superseded queues purchase.submitted and order.accepted, which held only this test's own marker messages.
Why: r001 renames the queues; the contract paragraph stated the old rule and the judged criterion requires the new one. A definitions import adds but never removes, so the old queues stayed in the rabbitmq-data volume, bound to fennel.events, and would collect a copy of every test message.
Alternatives: leave the superseded queues, which grow by one message per event per test run; remove the volume, which the plan forbids in the test and would discard more than needed.

## L-012 · observation · engineer · 2026-11-30T16:49Z
What: ADR-0034 still says each event has one queue "named after the event alone", and its consequence bullet says a second consuming service is not covered by the naming rule. Revision r001 replaced that rule with <consumer>.<event>, and docs/ is outside the engineer's write area, so it is left for the technical writer.
Evidence: docs/decisions/0034-broker-topology-from-definitions-file.md:13,19; plan.md Revisions r001.

## L-013 · observation · engineer · 2026-11-30T16:49Z
What: Any broker volume created before this commit keeps the superseded queues purchase.submitted and order.accepted and their bindings, because a definitions import never deletes. This worktree's broker shares the fennel Compose project and volume with other checkouts; it is cleaned. Another developer's volume would need the two queues deleted by hand or the volume recreated.
Evidence: rabbitmqctl list_queues after restart showed four queues until the old two were deleted.

## L-014 · decision · technical-writer · 2026-11-30T16:50Z
Refs: L-005, L-010, L-012, I-004, I-005
Where: docs/decisions/0035-queue-per-consumer-of-each-event.md
What: Fix I-005 with a new ADR-0035 that supersedes ADR-0034 and restates the whole topology decision with the r001 reasons and rejected alternatives. Change only ADR-0034's Status line, update the index, and point docs/ARCHITECTURE.md at ADR-0035. ADR-0035 also records that loading the definitions deletes nothing, so an undeclared queue stays in the volume (L-011, L-013). For I-004, change nothing: contracts/events.md already states the r001 rule (L-011, commit 8baeacb), and it matches rabbitmq/definitions.json.
Why: r001 expects ADR-0034 to record the reasons, but ADR-0034 is committed, the ADR rules make its substance immutable, and the paths stop gate rejects any change beyond its Status line, even before a merge. docs/decisions/README.md says a changed decision gets a new ADR.
Alternatives: rewrite ADR-0034 in place, which gives one clean record but which the gate blocks for an agent (the user can still choose it by hand before the merge); delete ADR-0034 and reuse its number, which the same gate blocks.

## L-015 · ruling · reviewer · 2026-11-30T16:51Z
Refs: L-011
Verdict: accept

## L-016 · ruling · reviewer · 2026-11-30T16:51Z
Refs: L-014
Verdict: escalate
Why: Revision r001 says its Facts give the reasons "for ADR-0034 to record", but the work records them in a new ADR-0035 and marks ADR-0034 superseded. ADR-0034 has never reached main, so the merge would add an ADR that is superseded on arrival and permanently takes number 0034. The paths gate stops an agent from rewriting ADR-0034, so only the user can choose the alternative. The user decides: keep ADR-0034 (superseded) plus ADR-0035 as committed, or rewrite ADR-0034 in place with the r001 reasons and drop ADR-0035, by hand or by revising the plan.
