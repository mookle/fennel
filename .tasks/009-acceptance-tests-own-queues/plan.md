# Task: Acceptance tests read the broker through queues of their own

A prerequisite of roadmap items 11 and 12. Tasks 010 and 011 attach consumers to `order.purchase.submitted` and `product.order.accepted`. A consumer takes each message as it arrives, so any test that counts or takes messages from those queues breaks. This task changes `tests/acceptance/002-cart-facade-api.test.sh`, `tests/acceptance/006-compose-rabbitmq.test.sh` and `tests/acceptance/007-cart-publishes-on-checkout.test.sh` so they observe what reaches `fennel.events` through temporary queues the test declares, binds and deletes itself. They then pass whether or not a service consumes the queues the broker defines. Tasks 010 and 011 write their tests in the same way.

"The service queues" means `order.purchase.submitted` and `product.order.accepted`. "A test queue" means a queue that an acceptance test declares and binds through the RabbitMQ management API of the project, called as `dev`. "The three tests" means the files 002, 006 and 007 named above.

## Outcome
1. None of the three tests gets messages from a service queue (`POST /api/queues/%2F/<service queue>/get`), purges one, or counts its messages.
2. Each test queue's name starts with `test.`, and a part unique to the run.
3. Each test queue is declared with the argument `x-expires`, so the broker deletes it even when the test that declared it is killed.
4. After each of the three tests exits, whether it passes or fails, the broker holds no queue that the run declared.
5. For 006 Outcome 7, the test shows that `fennel.events` binds `order.purchase.submitted` with routing key `purchase.submitted` and binds no other key to it. It also shows that a message published with routing key `purchase.submitted` reaches a test queue bound with that key, and does not reach a test queue bound with `order.accepted`.
6. For 006 Outcome 8, the test shows the same for `product.order.accepted` and routing key `order.accepted`.
7. For 006 Outcome 13, the test shows that no test queue from the run remains.
8. For 007 Outcomes 2 to 11 and 16, the test reads each published message from a test queue bound with routing key `purchase.submitted`, declared before the checkout. Outcome 2 becomes: each checkout delivers exactly one message to that test queue.
9. No test fails at setup because a service queue holds messages.
10. Each of the three tests passes against the current stack, with nothing consuming the service queues.
11. Each of the three tests passes while a consumer is attached to each service queue and acks every message it gets.
12. The 002 test no longer takes back the messages its checkouts publish. Checkout's publish is task 007's to prove, and the 002 test covers only what its own plan names.

## Judged criteria
- Each check still proves its plan's Outcome line, as the plan reads after this task's changes, and not something weaker. Where a check now proves the line differently, a comment beside it says how.
- The helpers that declare, bind, read and delete a test queue read the same way in the 006 and 007 files, so tasks 010 and 011 can copy them.
- `tests/acceptance/README.md` says that a test observes the broker through test queues of its own, never through the service queues, and why.
- The header comments of the three tests no longer say that they fail when a queue is not empty or that they take back the messages they publish, and they say what they do in place of that.

## Out of scope
- Any change under `apps/`, to `compose.yaml`, or to `rabbitmq/definitions.json` or `rabbitmq/rabbitmq.conf`. A test queue is a fixture of a test run, not part of the topology the broker loads (ADR-0034).
- Editing the `plan.md` of tasks 006 or 007.
- A shared helper library that the tests source. Each test stays one self-contained file, as `tests/acceptance/README.md` requires.
- Any acceptance test other than 002, 006 and 007.
- A consumer for a service queue, except one the engineer runs by hand to prove line 11.
- Stopping, restarting or reconfiguring any Compose service, removing volumes, or purging a queue.

## Facts
- The user chose this approach over having tasks 010 and 011 each fix the tests they break. Reason: the two tasks run in parallel and would both edit the 006 test (user, planning).
- 007 Outcome 2 also says that `product.order.accepted` gains no message. After task 010, `order` publishes `order.accepted` in response to every checkout, so a test can no longer tell a message from `cart` with that key apart from one from `order`. The test drops that half of the check. 007 Outcome 3, which checks the routing key of the message itself, still shows that `cart` publishes with `purchase.submitted` (planning).
- `dev` has configure, write and read permission `.*` on the vhost, so it can declare, bind and delete queues (`rabbitmq/definitions.json`).
- The management API declares a queue with `PUT /api/queues/%2F/<name>`, binds it with `POST /api/bindings/%2F/e/fennel.events/q/<name>` and a `routing_key`, lists the bindings of a queue with `GET /api/queues/%2F/<name>/bindings`, and deletes a queue with `DELETE /api/queues/%2F/<name>`.
- A classic, non-durable test queue with an `x-expires` of a few minutes is enough. Quorum queues are for the service queues (task 006).
- Every queue gets an implicit binding from the default exchange (`""`) under its own name. The binding checks in lines 5 and 6 look only at bindings whose source is `fennel.events`.
- Line 11 may be proved by hand. One way is a throwaway container on the network `fennel_default` that consumes both service queues as `dev`. The engineer records how they proved it in the log.
- The existing tests are `tests/acceptance/002-cart-facade-api.test.sh`, `tests/acceptance/006-compose-rabbitmq.test.sh` and `tests/acceptance/007-cart-publishes-on-checkout.test.sh`, and they follow `tests/acceptance/README.md`. Since task 007, the 002 test checks that `order.purchase.submitted` is empty at setup and takes back its checkouts' messages at teardown. That bookkeeping goes, and nothing replaces it.
- Until task 010 lands, messages that the 002 test's checkouts publish stay in `order.purchase.submitted` in the tree's own project. `order` consumes them once it runs. That is accepted (planning).
- This task starts after task 013 lands, and its tests find the management API's URL with `docker compose port rabbitmq 15672`, as task 013 sets out. It may run in parallel with task 012.
- Tasks 010 and 011 run after this one, and their tests use test queues in the same way.

## Revisions
