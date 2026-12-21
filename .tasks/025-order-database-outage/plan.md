# Task: `order` waits out a database outage without losing `purchase.submitted`

When the database fails, `order` requeues the message at once. During an outage a message can use up its 20 deliveries, and the broker then dead-letters a valid Purchase, so its Orders are never created. This task makes `order` wait for the database before it requeues, by the same rule as `product` in task 024.

"A database failure" means that any read or write `order` makes for a message fails: creating the Orders, running the acceptance policy, or reading the Orders to publish. "The database is unreachable" means that a check of the database made straight after a database failure also fails. "The wait" means the time from that failed check until a check succeeds or `order` gets SIGTERM.

## Outcome

1. On a database failure with the database unreachable, `order` neither acks nor rejects the message until the wait ends.
2. During the wait, `order` checks the database every 2 seconds, and handles no other message.
3. When a check succeeds, `order` requeues the message and resumes handling messages, without a restart.
4. Every valid `purchase.submitted` that arrives during an outage becomes exactly one Order per shop after the database is back, each with its `order.accepted` published, and none reaches `order.purchase.submitted.dead-letter`.
5. On a database failure with the database reachable, `order` requeues the message at once, as it does today.
6. When a publish fails, `order` requeues the message as it does today, with no check of the database and no wait.
7. On SIGTERM during the wait, `order` ends the wait at once and its container exits within 8 seconds of the signal, before Docker would kill it. The message in hand goes back to `order.purchase.submitted`.
8. `order` logs the start of each wait once at warning level, with the reason and the `purchase_id`, and its end once at info level when the database is back. The wait logs nothing for the failed checks between them.
9. `scripts/check.sh` exits 0.

## Judged criteria

- `apps/order/README.md`, `docs/services/order.md`, and "Consumer behaviour (`order`)" in `contracts/events.md` agree with the code on what happens after a database failure, both with the database reachable and with it unreachable, and after a failed publish.
- The moduledoc of `Order.Consumer` describes the wait.

## Out of scope

- `apps/product`, which task 024 covers, and `apps/cart`.
- `rabbitmq/` and `compose.yaml`, the delivery limit and the stop grace period included.
- Any change to how `Order.Publisher` connects, publishes or times out (user, planning).
- Classifying database errors by type, or dead-lettering any database failure at once.
- What `/healthz` returns, and when.
- Replaying messages that are already in a dead-letter queue.
- Handling more than one message at a time.

## Facts

### Decisions made while planning

- User: this is its own task, and it covers database outages only. When the broker is down, the consumer loses its connection too, so it uses up no deliveries while it is disconnected. A publish with no connection already waits 5 seconds.
- User: the rule is task 024's. Stop handling messages, check the database every 2 seconds, then requeue the message and carry on. SIGTERM ends the wait at once, and the unacked message goes back to the queue.
- Planner: the check decides, not the type of the error (Outcome 5).
- Planner: `Order.Health.check/2` is the check. It gives up after 2 seconds, so a database that hangs counts as unreachable. The 2 seconds of Outcome 2 are the pause between the end of one check and the start of the next.
- Planner: once `order` is shutting down, a database failure starts no wait. This covers the messages that Broadway has already fetched and still hands to the processor as it drains.
- Planner: on SIGTERM, an explicit requeue and closing the connection with the message unacked both satisfy Outcome 7.
- No ADR. ADR-0036 sets the delivery limit, and this task does not change it.

### Code

- `apps/order/lib/order/consumer.ex`: a database failure raises in `handle_message/3`, Broadway marks the message as failed, and `on_failure: :reject_and_requeue` requeues it. There is one processor with `max_demand: 1`, so a wait inside `handle_message/3` holds back every other message. `prefetch_count` is 10.
- A wait inside `handle_message/3` blocks the processor, and Broadway's drain waits for its processors. The wait therefore needs its own way to learn that `order` is shutting down. The plan leaves the mechanism to the engineer. Record the choice as a decision.
- `Order.Repo` keeps `DBConnection`'s default backoff, so it can reconnect up to about 30 seconds after the database is back (`apps/order/README.md`). The wait can last that much longer. Do not change the backoff.
- RabbitMQ closes a channel that holds a message unacked for 30 minutes by default. In a longer outage each closure costs one delivery, which is accepted.
- `cart` and `order` share no code (ADR-0014).

### Tests

- Prove Outcome 1, 2, 3, 5, 6 and 8 with unit tests in `apps/order/test/order/consumer_test.exs`. Take the check and the interval as options of `Order.Consumer`, as it takes `:policy` today, so a test can set both.
- Prove Outcome 4 with a system scenario in `tests/system/features/resilience.feature`. Stop the run's `order-db`, publish more than one `purchase.submitted`, wait until `order` logs the wait, and start `order-db` again. Then exactly one `order.accepted` arrives for each shop of each Purchase, and none of the Purchases is in the dead-letter queue. A container of the scenario's own would share the queue with the run's `order`, so the scenario stops the run's database instead.
- Keep `order-db` stopped long enough that the scenario fails against the code before this change. Confirm that it does, and record it in the log. Allow for the 30-second reconnect in the timeout after the start.
- Register the cleanup that starts `order-db` before the scenario stops it (rule 12 of `tests/system/README.md`). `docker.restore` in `support/docker.py` does this. Restore `order` as well, so it is healthy before the next scenario. Follow rule 5 for the absence from the dead-letter queue.
- Prove Outcome 7 with a unit test for the end of the wait, and a system scenario for the exit within 8 seconds. The scenario needs an `order` container to be in the wait when it gets SIGTERM, so make the test certain of that from its log.
- The existing tests under "line 5: a write that fails" hold today's behaviour, which Outcome 5 keeps.

### Documentation

- The engineer edits `contracts/events.md`, because the technical-writer's write scope does not include `contracts/` (task 022, L-021). Only the prose of "Consumer behaviour (`order`)" changes.
- Prose follows `docs/AUTHORING.md`.
- Task 024 also edits `resilience.feature` and `contracts/events.md`, in other sections.

## Revisions
