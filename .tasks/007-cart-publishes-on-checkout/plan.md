# Task: `cart` publishes a fixed `purchase.submitted` on checkout

Roadmap item 9. On `POST /v1/carts/{id}/checkout`, `cart` publishes one fixed `purchase.submitted` message to the exchange `fennel.events`, waits for the broker's publisher confirm, and only then returns 202. Checkout stays a facade: the message's `data` is fixed, and it ignores the cart id. When the broker does not take the message, checkout returns 502.

"Checkout" means `POST /v1/carts/{id}/checkout`. "The message" means the message that one checkout publishes. "The fixed purchase id" means the value of `Cart.Router.purchase_id/0`. "The configured AMQP URL" means the value that `config/runtime.exs` reads from `FENNEL_CART_AMQP_URL`. "The queue" means `order.purchase.submitted`, and "the management API" means `http://127.0.0.1:15672/api` called as `dev` (task 006).

## Outcome
1. With the Compose stack up (`docker compose up -d --wait rabbitmq product cart`), checkout on `http://127.0.0.1:4000` returns 202 with the body `{"purchase_id": <the fixed purchase id>}`, as before this task.
2. After that checkout, the queue holds exactly one more message than before it, and `product.order.accepted` holds no more than before.
3. The message is published to `fennel.events` with routing key `purchase.submitted`.
4. The message's properties have `delivery_mode` 2 (persistent), `content_type` `application/json`, `type` `purchase.submitted`, and `message_id` equal to the envelope's `id`.
5. The message body is a JSON envelope with exactly the fields `id`, `type`, `occurred_at`, `version` and `data`. `id` is a lowercase UUIDv7 string, `type` is `purchase.submitted`, `version` is `1`, and `occurred_at` is an RFC 3339 UTC timestamp no earlier than the start of the checkout request.
6. The envelope's `data` validates against the `purchase.submitted` `data` schema in `contracts/events.md`.
7. `data.purchase_id` equals the fixed purchase id that checkout returns.
8. `data.lines` holds two lines, one for `sku_id` `019df244-fa20-72b6-a1cf-300ff7354d1d` with `shop_id` `shop_42` and one for `sku_id` `019dfdbc-4f70-7952-bc65-165ee40433e7` with `shop_id` `shop_7`. Each line's `sku_code`, `name`, `unit_price` and `currency` are the values of that SKU in the `SkuBatch` example of `contracts/product.openapi.yaml`. The first line also carries that SKU's `description`.
9. `data.shipping` holds `currency` `GBP`, `total` `3.9500`, and one line per SKU with the cost from the `ShippingQuote` example of `contracts/product.openapi.yaml`.
10. Every amount in `data` is a string with exactly four decimal places.
11. Checkout returns 202 only after the broker has confirmed the message. When the broker nacks the message, or sends no confirm within 5 seconds, checkout returns 502.
12. A `cart` container on the Compose network whose AMQP URL names a host at which nothing listens starts, reports healthy on `/healthz`, and returns 502 on checkout.
13. A `cart` container on the Compose network whose AMQP URL holds the `cart` user with a wrong password returns 502 on checkout.
14. Every 502 from checkout has `Content-Type: application/json` and a body with the string fields `code` and `message`, and `code` is `broker_unavailable`.
15. No 502 body from checkout contains the AMQP password.
16. After the connection to the broker drops, `cart` reconnects without a restart, and a later checkout returns 202 and publishes the message.
17. The release refuses to start when `FENNEL_CART_AMQP_URL` is unset, empty or only whitespace, and its error names the variable.
18. `POST /v1/carts` and add publish no message, and keep their status codes and bodies.

## Judged criteria
- `contracts/cart.openapi.yaml` declares the 502 response on checkout with the existing error schema and a `broker_unavailable` example. The `info.description` and the checkout operation's description say that checkout publishes `purchase.submitted` and returns 502 when the broker does not confirm it. The rest of the contract still describes the facade accurately.
- The unit test for line 6 extracts the schema from `contracts/events.md` at test time. Nothing transcribes it by hand (ADR-0015, applied to the event contract).
- The broker connection and the publish live in modules separate from `Cart.Router`, so item 22 can replace the fixed payload without changing the router's HTTP handling, and the connection process sits under `Cart.Supervisor`.
- `cart` logs each failed publish and each lost connection once, at warning level or above, with the reason. No log line contains the AMQP password.
- The `Cart.Router` moduledoc and `apps/cart/README.md` say that checkout publishes `purchase.submitted`, wait for the confirm, return 502 when the broker does not take it, and document `FENNEL_CART_AMQP_URL`. The README states that `cart` starts without the broker.
- The `cart` entry in `compose.yaml` sets `FENNEL_CART_AMQP_URL`, and its comment says that `cart` starts without `rabbitmq`. The comment beside `rabbitmq` that holds the passwords stays the one source of the plaintext, or the URL refers to it.

## Out of scope
- Any change under `apps/product`, or any file for `apps/order`.
- Any change to `rabbitmq/definitions.json`, `rabbitmq/rabbitmq.conf` or the `rabbitmq` service in `compose.yaml`.
- A `depends_on` from `cart` to `rabbitmq`.
- Building the payload from a Cart, calling `product` on checkout, minting a `purchase_id`, or stopping a cart process (items 20 to 22).
- A Purchase table, an outbox, or retrying a failed publish.
- Declaring an exchange, queue or binding from `cart` (ADR-0034).
- Consuming any message in `cart`.
- Narrowing the `cart` user's broker permissions.
- Stopping, restarting or reconfiguring any Compose service, removing volumes, or purging a queue in the acceptance test.

## Facts
- The AMQP client is the `amqp` Hex package (pma/amqp). Broadway is for consumers and does not fit a publisher (user, planning).
- Checkout waits for the publisher confirm now, rather than at item 22 (user, planning). Put the channel in confirm mode (`AMQP.Confirm.select/1`) and wait with a 5-second bound (planning).
- A failed publish gives 502 with code `broker_unavailable`, in the same shape as add's `product_unavailable` (user, planning).
- `cart` starts and stays healthy without `rabbitmq`. It connects in the background and reconnects after a lost connection. There is no Compose `depends_on`. While there is no connection, checkout returns 502 at once and does not wait for a reconnect (user, planning).
- One variable, `FENNEL_CART_AMQP_URL`, carries the broker URL with the credentials. Compose sets it to `amqp://cart:cart-password@rabbitmq:5672`. The release requires it, as it requires the product variables (user, planning; `config/runtime.exs`). The password is in the comment beside `rabbitmq` in `compose.yaml`.
- The envelope `id` is a fixed lowercase UUIDv7 in the facade, the same for every publish. `order` dedupes on `purchase_id`, not on the envelope id, so a fixed id does no harm here (user, planning). `occurred_at` is the time of the publish.
- The fixed `data` comes from the `SkuBatch` and `ShippingQuote` examples in `contracts/product.openapi.yaml`, so the two lines belong to two shops and item 11 has a split to make (user, planning). `user_id`, `delivery_address` and each line's `quantity` are fixed values of the engineer's choosing that satisfy the schema. The production code holds the fixed payload as literals. Item 27 removes it.
- `contracts/events.md` holds the `data` schema as JSON Schema 2020-12 in a fenced block under `#### \`data\` schema` in the `purchase.submitted` section. The test validates with a test-only 2020-12 validator, such as JSV (user, planning). The envelope has no JSON Schema in the contract, so line 5 is checked field by field.
- The envelope struct is defined in `cart`, and no library shares it (ADR-0014).
- Port 5672 is not published on the host (task 006), so `mix test` cannot reach the broker. The unit tests stand in for the broker, and the acceptance test proves delivery through the running stack.
- `scripts/check.sh` runs `mix test` with the product variables unset. The test config must supply its own values, and the tests must not need `FENNEL_CART_AMQP_URL`. The user adds `-u FENNEL_CART_AMQP_URL` to that line of `scripts/check.sh` (planning).
- The management API takes a message from a queue with `POST /api/queues/%2F/order.purchase.submitted/get` and `ackmode` `ack_requeue_false`, and the response includes the properties and the payload. Nothing consumes the queue yet, so the acceptance test may fail at setup when the queue is not empty, and it removes every message its checkouts publish (task 006 pattern; `tests/acceptance/006-compose-rabbitmq.test.sh`).
- Lines 12, 13 and 16 run the `fennel-cart` image with `docker run`, joined to the network `fennel_default`, on a loopback port other than 4000, and remove the container afterwards, as `tests/acceptance/005-cart-calls-product-on-add.test.sh` does. Line 16 may be proved by closing the container's connection through the management API (`DELETE /api/connections/<name>`), which leaves the `rabbitmq` service running.
- The acceptance test is `tests/acceptance/007-cart-publishes-on-checkout.test.sh`, and it follows `tests/acceptance/README.md`.
- Task 008 (the `order` project) runs in parallel and also edits `compose.yaml`, in other service blocks. Keep this task's `compose.yaml` changes to the `cart` entry.

## Revisions

### r001
Refs: L-008
- The contents of `scripts/check.sh` have bee updated. The engineer must recheck their work against the current version.
