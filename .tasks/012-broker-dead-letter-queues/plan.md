# Task: Dead-letter queues for the service queues

Adds dead-lettering to the broker topology. A message that a consumer rejects without requeue, or that passes the delivery limit, moves to a dead-letter queue for that service queue, and isn't dropped. Nothing consumes the dead-letter queues. An operator inspects them in the management UI. The topology stays in `rabbitmq/definitions.json` (ADR-0034). Tasks 010 and 011 rely on it.

"The service queues" means `order.purchase.submitted` and `product.order.accepted`. "The management API" means the RabbitMQ management API of the project, called as `dev`. "A test queue" means a queue that the acceptance test declares, binds and deletes itself, as task 009 defines.

## Outcome
1. The vhost holds an exchange `fennel.dead-letter` of type `direct`, with `durable` true and `auto_delete` false.
2. The vhost holds a queue `order.purchase.submitted.dead-letter` with `durable` true and the argument `x-queue-type` equal to `quorum`.
3. The vhost holds a queue `product.order.accepted.dead-letter` with `durable` true and the argument `x-queue-type` equal to `quorum`.
4. `fennel.dead-letter` binds `order.purchase.submitted.dead-letter` with routing key `order.purchase.submitted` only, and binds `product.order.accepted.dead-letter` with routing key `product.order.accepted` only.
5. The effective policy of `order.purchase.submitted` sets `dead-letter-exchange` `fennel.dead-letter`, `dead-letter-routing-key` `order.purchase.submitted`, `dead-letter-strategy` `at-least-once`, `overflow` `reject-publish` and `delivery-limit` 20.
6. The effective policy of `product.order.accepted` sets the same keys, with `dead-letter-routing-key` `product.order.accepted`.
7. Neither dead-letter queue has a policy that sets a `dead-letter-exchange`.
8. The arguments of the service queues are unchanged: `x-queue-type` `quorum` and nothing else.
9. A message published to `fennel.dead-letter` with routing key `order.purchase.submitted` reaches a test queue bound with that key, and doesn't reach a test queue bound with `product.order.accepted`. The same holds the other way round.
10. A message rejected without requeue from a service queue reaches a test queue bound to `fennel.dead-letter` with that service queue's name as the routing key. This line is proved while nothing consumes the service queue.
11. After the broker restarts on a volume that already holds the topology from task 006, it loads the new definitions, and lines 1 to 8 hold.
12. The tests from tasks 006 and 007 still pass.

## Judged criteria
- The `Delivery semantics` section of `contracts/events.md` says that each service queue has its own dead-letter queue, named `<queue>.dead-letter` and fed through `fennel.dead-letter`. It says that a consumer rejects a message it cannot handle without requeue, that a message past 20 deliveries is dead-lettered, and that dead-lettering is at-least-once. Nothing else in the file changes meaning.
- The `rabbitmq` comments in `compose.yaml` and `rabbitmq/rabbitmq.conf` name the dead-letter exchange and the policies among what the broker loads, and say that nothing consumes the dead-letter queues.
- A new ADR-0035 records the decision. It covers one dead-letter queue per service queue, the policy in place of queue arguments, the delivery limit of 20, at-least-once dead-lettering, rejecting malformed messages in place of acking them, and the rejected alternatives in Facts. It rests on ADR-0034 and ADR-0006, and the index in `docs/decisions/README.md` lists it. The technical writer writes it in the pipeline (user, planning).

## Out of scope
- Any change under `apps/`. Tasks 010 and 011 change the consumers.
- A consumer, a replay tool, or a script that moves messages back from a dead-letter queue.
- A TTL, a length limit, or a policy on any queue other than the service queues.
- Changing the arguments of the service queues, or deleting or redeclaring them.
- Narrowing any user's permissions, or adding a user.
- Any change to an existing acceptance test. Task 009 changes those that read the service queues.
- Removing volumes, or purging a queue, in the acceptance test.
- Restarting any Compose service other than `rabbitmq` in the acceptance test.

## Facts
- One dead-letter queue per service queue, named `<queue>.dead-letter` (user, planning). Reason: each dead message sits beside the service that failed to handle it. Rejected: one shared dead-letter queue for every service.
- Dead-lettering is set through broker policies in `rabbitmq/definitions.json`, one per service queue, and not through queue arguments (user, planning). Reason: RabbitMQ never changes the arguments of a queue that already exists, so new arguments would clash with the queues in the `rabbitmq-data` volume, and the volume would have to be deleted. A policy can change at any time. Rejected: `x-dead-letter-exchange` and related queue arguments.
- Each policy's `pattern` matches exactly one service queue (anchored, with escaped dots), so it never matches a dead-letter queue or a test queue.
- Each policy sets `dead-letter-routing-key` to its queue's name, and the direct exchange routes on it. A dead message otherwise keeps its original routing key, so a second consumer of one event would send its dead messages to the same dead-letter queue as the first (planning).
- The delivery limit stays at RabbitMQ 4's default of 20, and the policy states it explicitly (user, planning).
- Dead-lettering is `at-least-once`, so a message isn't lost between its queue and the dead-letter queue (user, planning; `contracts/events.md`, at-least-once delivery). RabbitMQ requires `overflow` `reject-publish` on the source queue for it, and works only on quorum queues.
- Consumers reject a malformed message without requeue, so it is dead-lettered, in place of acking it (user, planning). Tasks 010 and 011 implement that.
- Nothing consumes the dead-letter queues. They are for inspection by hand in the management UI (user, planning).
- The broker loads the definitions file at every start (`rabbitmq/rabbitmq.conf`), so a restart picks up the change on the existing volume. Compose doesn't recreate a container when a bind-mounted file changes. The acceptance test recreates `rabbitmq` in its own project (`docker compose up -d --force-recreate --wait rabbitmq`) before its checks, which also proves line 11 when the volume already holds the old topology. Task 013 makes that safe, because no other tree shares the broker. Every service reconnects on its own (tasks 007, 010, 011) (user, planning).
- The management API shows a queue's policy as `policy` and `effective_policy_definition` in `GET /api/queues/%2F/<name>`, and lists policies at `GET /api/policies/%2F`.
- Line 10 publishes a message to a service queue through `fennel.events`, gets it back through `POST /api/queues/%2F/<queue>/get` with `ackmode` `reject_requeue_false`, and watches a test queue bound to `fennel.dead-letter`. This touches a service queue, which task 009 rules out once a consumer exists. Once tasks 010 and 011 land, those tasks prove dead-lettering through their consumers, and this check is skipped when the service queue has a consumer, printing why. A copy of the message stays in the dead-letter queue, and that is accepted (planning).
- The acceptance test is `tests/acceptance/broker-dead-letter-queues.test.sh`, named after its behaviour. It follows `tests/acceptance/README.md` and the test-queue approach of task 009, and may run in parallel with task 009. It starts after task 013 lands, and finds the management API's URL as task 013 sets out.
- Tasks 010 and 011 start after this task lands.

## Revisions
