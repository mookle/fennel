# Task: `order` consumes `purchase.submitted` and publishes a fixed `order.accepted`

Roadmap item 11. `order` consumes the queue `order.purchase.submitted` with Broadway. For each message, it logs the message, publishes two fixed `order.accepted` messages to `fennel.events` (one for each shop in the fixed Purchase that `cart` publishes), waits for the broker to confirm both, and then acks. The `order.accepted` payloads are fixed, except that each one copies the incoming `data.purchase_id`. `order` does no domain work. It doesn't split the lines, write to its database or dedupe.

"The queue" means `order.purchase.submitted`. "A test queue" means a queue that the acceptance test declares and binds to `fennel.events` through the management API, as task 009 defines. "A valid message" means a message whose body is a JSON envelope with `type` `purchase.submitted` and a string `data.purchase_id`. "The two shops" means `shop_42` and `shop_7`, the shops of the fixed Purchase that `cart` publishes (task 007).

## Outcome
1. With the Compose stack up (`docker compose up -d --wait rabbitmq order`), `order` holds one consumer on the queue.
2. When a valid message is published to `fennel.events` with routing key `purchase.submitted`, a test queue bound with routing key `order.accepted` receives exactly two messages whose `data.purchase_id` equals the `data.purchase_id` of the incoming message.
3. One of those two messages has `data.shop_id` `shop_42`, and the other has `shop_7`.
4. Each of the two has `data.purchase_id` equal to the `data.purchase_id` of the incoming message.
5. The two have different `data.order_id` values, and each is a lowercase UUIDv7 string.
6. The `shop_42` message's `data.lines` is exactly one line: `sku_id` `019df244-fa20-72b6-a1cf-300ff7354d1d` with `quantity` 1. The `shop_7` message's `data.lines` is exactly one line: `sku_id` `019dfdbc-4f70-7952-bc65-165ee40433e7` with `quantity` 2.
7. Each `data` validates against the `order.accepted` `data` schema in `contracts/events.md`.
8. Each message body is a JSON envelope with exactly the fields `id`, `type`, `occurred_at`, `version` and `data`. `id` is a lowercase UUIDv7 string, the two messages have different `id` values, `type` is `order.accepted`, `version` is `1`, and `occurred_at` is an RFC 3339 UTC timestamp. `data.accepted_at` is an RFC 3339 UTC timestamp no earlier than the publish of the incoming message.
9. Each message's properties have `delivery_mode` 2 (persistent), `content_type` `application/json`, `type` `order.accepted`, and `message_id` equal to the envelope's `id`.
10. Each message is published to `fennel.events` with routing key `order.accepted`.
11. `order` acks a valid message once the broker has confirmed both `order.accepted` messages, and not before.
12. `order` logs each valid message it consumes once, at info level, with the envelope `id`, `type` and `data.purchase_id`.
13. When a message is not a valid message, `order` logs it once at warning level, publishes nothing, and rejects it without requeue, so it reaches `order.purchase.submitted.dead-letter` through `fennel.dead-letter` (task 012).
14. When a publish is nacked, or gets no confirm within 5 seconds, `order` returns the message to the queue with a requeue.
15. A checkout on `cart` (`POST /v1/carts/<id>/checkout`) with `rabbitmq`, `cart` and `order` up leads to at least one `order.accepted` message in a test queue for each of the two shops, each with `data.purchase_id` equal to the `purchase_id` that checkout returned.
16. An `order` container whose AMQP URL names a host at which nothing listens starts and reports healthy on `/healthz`.
17. After every connection `order` holds to the broker drops, `order` reconnects without a restart, and for a valid message published after that, publishes its two `order.accepted` messages.
18. The release refuses to start when `FENNEL_ORDER_AMQP_URL` is unset, empty or only whitespace, and its error names the variable.
19. No log line from `order` contains the AMQP password.

## Judged criteria
- The consumer is a Broadway pipeline, and the publish of `order.accepted` sits in a module separate from it. Item 25 can then replace the fixed payloads without changing how messages are consumed or acked.
- The fixed `order.accepted` data is held as literals in one place in the production code, and a comment there says that item 27 removes it.
- The envelope is defined in `order`, and nothing in `order` names a module, dependency or config from `cart` or `product` (ADR-0014).
- The unit test for line 7 extracts the `order.accepted` schema from `contracts/events.md` at test time. Nothing copies it by hand (ADR-0015, applied to the event contract, as task 007 does).
- `apps/order/README.md` says that `order` consumes `purchase.submitted` and publishes `order.accepted`, documents `FENNEL_ORDER_AMQP_URL`, and says that `order` starts without the broker. The `order` entry in `compose.yaml` sets the variable, and its comment says that `order` does not wait for `rabbitmq`.
- `order` logs each lost connection and each failed reconnect once per run of failures, and each failed publish once, at warning level or above, with the reason, as `cart` does (`apps/cart/lib/cart/broker.ex`), so a broker that stays down does not flood the log. This holds even where `broadway_rabbitmq` logs every failed attempt by default.

## Out of scope
- Splitting the lines by `shop_id`, minting an `order_id` per Order, any table or migration, `processed_events`, dedupe, or the acceptance policy (items 23 to 25).
- Any change under `apps/cart` or `apps/product`, or to the `cart`, `product`, `product-db` or `rabbitmq` entries in `compose.yaml`.
- Any change to `rabbitmq/definitions.json` or `rabbitmq/rabbitmq.conf`, or declaring an exchange, queue or binding from `order` (ADR-0034).
- Any change to the dead-letter exchange, the dead-letter queues or their policies (task 012), or a retry delay.
- A `depends_on` from `order` to `rabbitmq`, or making `/healthz` depend on the broker.
- Narrowing the `order` user's broker permissions.
- Getting messages from, purging, or counting the messages in either service queue or either dead-letter queue in the acceptance test (`tests/acceptance/README.md`). Lines 11 and 14 are proved by unit tests. Line 13 is proved through a test queue bound to `fennel.dead-letter` with routing key `order.purchase.submitted`.
- Stopping, restarting or reconfiguring any Compose service, or removing volumes, in the acceptance test.
- Any other change to `tests/acceptance/broker-dead-letter-queues.test.sh`.

## Facts
- The consumer uses Broadway with `broadway_rabbitmq` (user, planning).
- `order` publishes one `order.accepted` per shop of the fixed Purchase: two messages, for `shop_42` and `shop_7`, whatever lines the incoming message holds (user, planning). The lines and quantities in line 6 are those of `cart`'s fixed Purchase (`apps/cart/lib/cart/checkout.ex`).
- Each `order.accepted` copies `data.purchase_id` from the incoming message, so a test or a reader of the logs can follow a Purchase through. Every other field is fixed, except the timestamps (user, planning).
- Each of the two messages has its own fixed `order_id` and its own fixed envelope `id`, both lowercase UUIDv7 literals, the same on every publish. `product` will dedupe on `order_id` at item 26, after the fixed data has gone (planning, following task 007's fixed envelope id).
- The broker's confirm means it has taken the message and routed it to the bound queues. It does not mean a consumer has read it. `order` acks the incoming message after both confirms, and not after anything is consumed (user, planning).
- A message that is not a valid message is rejected without requeue, so it is dead-lettered, in place of acking it (user, planning; task 012).
- A failed publish requeues the incoming message. A message past the delivery limit of 20 is dead-lettered to `order.purchase.submitted.dead-letter` (task 012).
- `order` connects in the background and reconnects after a lost connection, as `cart` does. There is no Compose `depends_on`, and the broker doesn't affect `/healthz` (user, planning; task 007).
- `FENNEL_ORDER_AMQP_URL` carries the broker URL with the credentials. Compose sets it to `amqp://order:order-password@rabbitmq:5672`, and the password is in the comment beside `rabbitmq` in `compose.yaml`. The release requires it, as it requires `FENNEL_ORDER_DSN` (planning; `apps/order/config/runtime.exs`).
- Port 5672 isn't published on the host, so `mix test` can't reach the broker. The unit tests stand in for it, for example with `Broadway.DummyProducer` and a client behaviour for the publish, and the acceptance test proves delivery through the running stack. The tests must not need `FENNEL_ORDER_AMQP_URL`. The user adds `-u FENNEL_ORDER_AMQP_URL` to the `mix test` line for `apps/order` in `scripts/check.sh` (planning).
- `apps/cart/lib/cart/broker.ex` is a working pattern for a confirm-mode publish with a 5-second bound and for keeping the password out of logs and crash reports. `order` may follow it, but it must not share code with `cart` (ADR-0014).
- The acceptance test publishes a valid message through the management API (`POST /api/exchanges/%2F/fennel.events/publish`), with a `data.purchase_id` unique to the run, so it can tell its own `order.accepted` messages apart. Lines 16 and 17 run the project's `order` image with `docker run` on the project's network, on a loopback port Docker picks, with `order-db` up and `FENNEL_ORDER_DSN` pointing at it, because `/healthz` queries the database. The test removes the container afterwards. Line 17 closes every connection the container holds with `DELETE /api/connections/<name>` (task 007 pattern), so both the consuming and the publishing side must reconnect.
- Other `order.accepted` messages can reach a test queue bound to `order.accepted`. Each run of the 007 test leaves a `purchase.submitted` in `order.purchase.submitted`, all with `cart`'s fixed `purchase_id`, and `order` works through that backlog when it starts. Line 2 therefore counts only the messages that carry the run's `purchase_id`, and line 15, whose `purchase_id` is the fixed one, accepts more than one message per shop (planning).
- Line 8 compares `data.accepted_at` with the time the test records before it publishes, at whole-second precision, so a timestamp `order` writes in whole seconds does not fail it (planning).
- Until task 011 lands, nothing consumes `product.order.accepted`, so the messages `order` publishes build up there. The acceptance test reads them only through its own test queue. `tests/acceptance/broker-dead-letter-queues.test.sh` (task 012) refuses to run its Outcome 10 against a service queue that holds messages, so this task changes it to skip that queue and print why, as it already skips a queue with a consumer (L-007).
- The acceptance test is `tests/acceptance/order-consumes-purchase-submitted.test.sh`, named after its behaviour and it follows `tests/acceptance/README.md`.
- The test finds every URL, the network and the image names as task 013 sets out. A malformed message the test publishes stays in the dead-letter queue, and that is accepted (planning).
- Task 011 runs in parallel and edits the `product` entry in `compose.yaml`. Keep this task's `compose.yaml` changes to the `order` entry.

## Revisions

### r001
Refs: L-007
- Facts: the build-up in `product.order.accepted` fails the 012 test's Outcome 10 setup, so this task changes that test to skip a service queue that holds messages, printing why.
- Out of scope: any other change to `tests/acceptance/broker-dead-letter-queues.test.sh`.

### r002
Refs: I-001
- `apps/order/README.md:23` should refer to any of the three variables. I've made the change - technical writer to review.
