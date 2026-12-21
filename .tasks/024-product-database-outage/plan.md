# Task: `product` waits out a database outage without losing `order.accepted`

When a write fails, `product` requeues the message at once. While the database is down each attempt fails in milliseconds, so a message can pass the delivery limit of 20 in under a second. The broker then dead-letters a valid message, and its stock is never decremented. This task makes `product` wait for the database before it requeues.

"The database is unreachable" means that a check of the database made straight after a failed write also fails. "The wait" means the time from that failed check until a check succeeds or `product` gets SIGTERM.

## Outcome

1. When a write fails and the database is unreachable, `product` neither acks nor rejects the message until the wait ends.
2. During the wait, `product` checks the database every 2 seconds, and handles no other message.
3. When a check succeeds, `product` requeues the message and resumes handling messages, without a restart.
4. Every valid `order.accepted` that arrives during an outage lowers the stock exactly once after the database is back, and none reaches `product.order.accepted.dead-letter`.
5. When a write fails but the database is reachable, `product` requeues the message at once, as it does today.
6. On SIGTERM during the wait, `product` ends the wait at once and exits 0 within 8 seconds of the signal. The message in hand goes back to `product.order.accepted`.
7. `product` logs the start of each wait once at warning level, with the reason and the `order_id`, and its end once at info level when the database is back. It logs nothing for the failed checks between them.
8. `scripts/check.sh` exits 0.

## Judged criteria

- `apps/product/README.md`, `docs/services/product.md`, and "Consumer behaviour (`product`)" in `contracts/events.md` agree with the code on what happens when a write fails, both with the database reachable and with it unreachable.
- The doc comments on `Handle` and `Run` describe the wait.

## Out of scope

- `apps/order`, which task 025 covers, and `apps/cart`.
- `rabbitmq/` and `compose.yaml`, the delivery limit included.
- Classifying Postgres errors by SQLSTATE, or dead-lettering any failed write at once (user, planning).
- The type of `sku_stock.available_quantity`, the range of a valid `quantity`, and pruning `processed_events` (user, planning).
- Replaying messages that are already in a dead-letter queue.
- Consuming more than one message at a time.

## Facts

### Decisions made while planning

- User: when the database is unreachable, stop handling messages, check it every 2 seconds, then requeue the message and carry on. An outage then costs a message about one delivery, not 20.
- Planner: the check decides, not the type of the error. A write that times out while the database still answers is requeued at once (Outcome 5).
- Planner: each check has a timeout of 2 seconds, so a database that hangs counts as unreachable. The 2 seconds of Outcome 2 are the pause between the end of one check and the start of the next.
- Planner: SIGTERM cancels a check in progress as well as the pause. If SIGTERM arrived before the write failed, `product` does not wait. The write itself keeps its own 5-second timeout, which a shutdown does not cancel (task 022).
- Planner: on SIGTERM, an explicit requeue and closing the connection with the message unacked both satisfy Outcome 6.
- No ADR. ADR-0036 sets the delivery limit, and this task does not change it.

### Code

- `apps/product/internal/consumer/handle.go`: `Handle` calls `Stock.Accept`, and `d.Reject(true)` on any error. It takes no context today, and the wait needs one that ends on SIGTERM.
- `apps/product/internal/consumer/consumer.go`: `consume` calls `Handle` for one delivery at a time, so a wait inside `Handle` holds back every other message, invalid ones included.
- `apps/product/cmd/product/main.go`: `consumeCtx` ends on SIGTERM, and `shutdownTimeout` is 8 seconds. The `*sql.DB` has `PingContext`, and its pool reconnects by itself.
- If the broker connection goes during the wait, the broker redelivers the message by itself. The later requeue then fails, is logged as today, and `Run` reconnects.
- RabbitMQ closes a channel that holds a message unacked for 30 minutes by default. In a longer outage each closure costs one delivery, which is accepted.

### Tests

- Prove Outcome 1, 2, 3, 5 and 7 with unit tests in `internal/consumer`, against a fake database check and with the interval shortened.
- Prove Outcome 4 with a system scenario in `tests/system/features/resilience.feature`. Stop the run's `product-db`, publish more than one `order.accepted`, wait until `product` logs the wait, and start `product-db` again. Then the stock falls by exactly the quantities published, and none of the messages is in the dead-letter queue. A container of the scenario's own would share the queue with the run's `product`, so the scenario stops the run's database instead.
- Keep `product-db` stopped long enough that the scenario fails against the code before this change. Confirm that it does, and record it in the log.
- Register the cleanup that starts `product-db` before the scenario stops it (rule 12 of `tests/system/README.md`). `docker.restore` in `support/docker.py` does this. Read the stock before the stop, and follow rule 5 for the absence from the dead-letter queue.
- Prove Outcome 6 with a unit test for the end of the wait, and a system scenario for the exit code and the time. The scenario needs a `product` container to be in the wait when it gets SIGTERM, so make the test certain of that from its log.
- `TestHandleRequeuesAMessageWhoseWriteFails` and `TestHandleRequeuesAndStoresNothingWhenAWriteFails` hold today's behaviour, which Outcome 5 keeps.

### Documentation

- The engineer edits `contracts/events.md`, because the technical-writer's write scope does not include `contracts/` (task 022, L-021). Only the prose of "Consumer behaviour (`product`)" changes.
- Prose follows `docs/AUTHORING.md`.
- Task 025 also edits `resilience.feature` and `contracts/events.md`, in other sections.

## Revisions
