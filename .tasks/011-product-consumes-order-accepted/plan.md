# Task: `product` consumes `order.accepted`, logs it and acks it

Roadmap item 12. `product` consumes the queue `product.order.accepted`, logs each message, and acks it. It doesn't decrement stock, write to its database or dedupe. The consumer runs beside the HTTP server in the one `product` process.

"The queue" means `product.order.accepted`. "A valid message" means a message whose body is a JSON envelope with `type` `order.accepted`, a string `data.order_id` and a string `data.purchase_id`. "The management API" means the RabbitMQ management API of the project, called as `dev` (task 006).

## Outcome
1. With the Compose stack up (`docker compose up -d --wait rabbitmq product`), `product` holds one consumer on the queue.
2. When a valid message is published to `fennel.events` with routing key `order.accepted`, `product` logs it once, at info level, with the fields `event_id`, `event_type`, `order_id` and `purchase_id`, taken from the envelope `id`, `type`, `data.order_id` and `data.purchase_id`.
3. `product` acks a valid message once it has logged it.
4. When a message is not a valid message, `product` logs it once at warning level and rejects it without requeue, so it reaches `product.order.accepted.dead-letter` through `fennel.dead-letter` (task 012).
5. `product` serves `GET /v1/skus:batchGet` as before while it consumes.
6. A `product` container whose AMQP URL names a host at which nothing listens starts and serves `GET /v1/skus:batchGet`.
7. After the connection to the broker drops, `product` reconnects without a restart, and consumes a message published after that.
8. `product` exits non-zero, with an error that names `FENNEL_PRODUCT_AMQP_URL`, when the variable is unset, empty or only whitespace.
9. On SIGTERM, `product` stops taking new messages, finishes the message it is handling, and exits 0 within the existing shutdown budget of 8 seconds.
10. No log line from `product` contains the AMQP password.

## Judged criteria
- The consumer sits in its own package under `apps/product/internal/`, apart from `httpapi` and `catalogue`, and the handling of one delivery is a function that a unit test calls without a broker. Item 26 can then put the decrement behind that function.
- `product` logs each lost connection and each failed reconnect once per run of failures, at warning level or above, with the reason, as `cart` does (`apps/cart/lib/cart/broker.ex`), so a broker that stays down does not flood the log.
- `apps/product/README.md` says that `product` consumes `order.accepted` and only logs it for now, documents `FENNEL_PRODUCT_AMQP_URL`, and says that `product` starts without the broker. The `product` entry in `compose.yaml` sets the variable, and its comment says that `product` does not wait for `rabbitmq`.
- The `order.accepted` envelope and payload types are defined in `product` (ADR-0014), and they name only the fields this task reads.

## Out of scope
- Decrementing `sku_stock`, `processed_events`, dedupe, any migration, or any database write (item 26).
- Any change under `apps/cart` or `apps/order`, or to the `cart`, `order`, `order-db` or `rabbitmq` entries in `compose.yaml`.
- Any change to `rabbitmq/definitions.json` or `rabbitmq/rabbitmq.conf`, or declaring an exchange, queue or binding from `product` (ADR-0034).
- A Compose healthcheck for `product`, a health endpoint, or making either depend on the broker.
- A `depends_on` from `product` to `rabbitmq`.
- Publishing any message from `product`.
- Any change to the dead-letter exchange, the dead-letter queues or their policies (task 012), or a prefetch tuned past the client's default.
- Narrowing the `product` user's broker permissions.
- Any change to `contracts/product.openapi.yaml`.
- Getting messages from, purging, or counting the messages in either service queue or either dead-letter queue in the acceptance test (`tests/acceptance/README.md`). Line 3 is proved by a unit test. Line 4 is proved through a test queue bound to `fennel.dead-letter` with routing key `product.order.accepted`.
- Stopping, restarting or reconfiguring any Compose service, or removing volumes, in the acceptance test.

## Facts
- The AMQP client is `github.com/rabbitmq/amqp091-go` (planning, agreed by the user).
- A message that is not a valid message is rejected without requeue, so it is dead-lettered, in place of acking it (user, planning; task 012).
- The log fields are the envelope `id`, `type`, `data.order_id` and `data.purchase_id` (user, planning). `product` logs with `log/slog` and a JSON handler (`apps/product/cmd/product/main.go`), so the acceptance test can find the line in `docker compose logs product` by `order_id`.
- On SIGTERM, consuming stops and the message in hand finishes, alongside the HTTP drain, inside the 8-second `shutdownTimeout` (user, planning; `apps/product/cmd/product/main.go`).
- `product` connects in the background and reconnects after a lost connection, as `cart` does. There is no Compose `depends_on` (user, planning; task 007).
- `FENNEL_PRODUCT_AMQP_URL` carries the broker URL with the credentials. Compose sets it to `amqp://product:product-password@rabbitmq:5672`, and the password is in the comment beside `rabbitmq` in `compose.yaml`. `loadConfig` in `apps/product/cmd/product/config.go` requires it, as it requires `FENNEL_PRODUCT_DSN` (planning).
- Port 5672 isn't published on the host, so `go test` can't reach the broker. The unit tests call the delivery handler directly, and the acceptance test proves consumption through the running stack. `scripts/check.sh` runs `go test ./...` with the developer's environment, and the tests must not need `FENNEL_PRODUCT_AMQP_URL`.
- The acceptance test publishes through the management API (`POST /api/exchanges/%2F/fennel.events/publish`), with a `data.order_id` unique to the run, and finds the log line by it. Lines 6 and 7 run the project's `product` image with `docker run` on the project's network, on a loopback port Docker picks, with a DSN for `product-db` and a `FENNEL_PRODUCT_TOKEN_*` variable, because `loadConfig` refuses to start without a caller and line 6 calls `batchGet` with that token. The test removes the container afterwards. Line 7 may close the container's connection with `DELETE /api/connections/<name>` (task 007 pattern). Line 9 runs against such a container too, never the Compose `product`.
- Task 010 has landed (#19), so `order` also publishes `order.accepted` messages, and `product` consumes those as well. The acceptance test looks only for the messages it published.
- Task 010 changed `tests/acceptance/broker-dead-letter-queues.test.sh` so that Outcome 10 skips a service queue that holds messages the test did not publish, which clears the setup failure in L-005 and L-012. This branch is rebased on `main` with that change, and makes no change of its own to that test (user, r001).
- The acceptance test is `tests/acceptance/product-consumes-order-accepted.test.sh`, named after its behaviour, and it follows `tests/acceptance/README.md`.
- The test finds every URL, the network and the image names as task 013 sets out. A malformed message the test publishes stays in the dead-letter queue, and that is accepted (planning).
- Keep this task's `compose.yaml` changes to the `product` entry.

## Revisions

### r001
Refs: L-005, L-012
- Facts: task 010 has landed, and its change to `broker-dead-letter-queues.test.sh` clears the Outcome 10 setup failure. This branch is rebased on it and does not change that test.
- Facts: the line on `order` publishing `order.accepted` now says 010 has landed, not that it might.
- Facts: the line saying task 010 runs in parallel is reduced to the rule that this task changes only the `product` entry in `compose.yaml`.
