# cart

The Cart service, in Elixir, with Bandit and Plug for HTTP. `docs/services/cart.md` holds the design. Run every command below from `apps/cart/` unless a step says otherwise.

## Running the service

Compose runs the service as `cart`, and it listens on host port 4000, on loopback only (ADR-0033). The host port follows `FENNEL_CART_HOST_PORT`, which a worktree sets empty so that Docker picks a free port (`compose.yaml`), and `docker compose port cart 4000` prints the address. From the repository root, start it with `docker compose up -d --build cart`. The service does not wait for any other service, so it starts alone, without `product` and without `rabbitmq`.

The image runs a `mix release`. The service reads its configuration from the environment, once, at start. A changed value takes a restart.

- `FENNEL_CART_PORT` is the listen port. It defaults to `4000`.
- `FENNEL_CART_PRODUCT_URL` is the base URL of the `product` API. Compose sets it to `http://product:8080/v1`.
- `FENNEL_CART_PRODUCT_TOKEN` is the bearer token `cart` presents to `product`. Compose sets it from the same value it gives `product` as `FENNEL_PRODUCT_TOKEN_CART`.
- `FENNEL_CART_AMQP_URL` is the URL of the RabbitMQ broker, with the user and password `cart` connects as. Compose sets it to `amqp://cart:cart-password@rabbitmq:5672`. No log line and no response body contains the password.

The release refuses to start if `FENNEL_CART_PRODUCT_URL`, `FENNEL_CART_PRODUCT_TOKEN` or `FENNEL_CART_AMQP_URL` is unset or empty, and its error names the variable. A value of only whitespace counts as empty. `mix test` needs none of them.

`GET /healthz` reports that the service is up. It takes no token:

```sh
curl -s localhost:4000/healthz
```

The response is `{"status":"ok"}`. If the tree publishes `cart` on another port, as a worktree does, replace `localhost:4000` with the address that `docker compose port cart 4000` prints.

Compose probes the same endpoint as the `cart` healthcheck, so `docker compose ps` shows the service as healthy once it answers.

To run the service without Docker:

1. Fetch the dependencies with `mix deps.get`.
2. Start the service with `MIX_ENV=prod mix run --no-halt`, with `FENNEL_CART_PRODUCT_URL`, `FENNEL_CART_PRODUCT_TOKEN` and `FENNEL_CART_AMQP_URL` set.

For a `product` that Compose runs, the URL is `http://localhost:8080/v1`. If the tree publishes `product` on another port, as a worktree does, replace `localhost:8080` with the address that `docker compose port product 8080` prints. Compose publishes no AMQP port on the host, so a service outside Docker cannot reach the Compose `rabbitmq`, and its checkout returns 502. `config/runtime.exs` reads the three variables only in the `prod` environment. In the `dev` environment the service starts, but an add with a valid body returns 500, so no user has a Cart, and checkout returns 404.

## Carts

A user has one Cart, and the path names the user, not the Cart: `POST /v1/users/{user_id}/cart/items` adds a CartItem, and `POST /v1/users/{user_id}/cart/checkout` checks out. A Cart has no id. The `user_id` is any non-empty path segment, compared exactly after percent-decoding. The API takes no auth, so any client can write to any user's Cart. `contracts/cart.openapi.yaml` gives every reply, with an example of each.

Each Cart is a process of its own, registered under its `user_id` in a `Registry` and started under a `DynamicSupervisor` (ADR-0012). The user's first successful add creates the Cart, and no endpoint creates one otherwise. A Cart lives only in memory, until the service restarts or the process exits. The service does not restart a Cart process that exits abnormally, so that Cart is gone, and the user's next add creates a new one.

A CartItem is a `sku_id`, the `shop_id` that `product` gives for the SKU, and a `quantity`, and the add replies with the CartItem the Cart now holds. An add of an SKU the Cart already holds adds the request's quantity to its line, and the reply carries the sum. The line takes the `shop_id` of the latest add. A Cart holds at most 100 distinct SKUs, the most `GET /skus:batchGet` resolves in one call. An add of another SKU then returns 422 with the code `cart_full`.

## Calls to product

The add first validates its body. It reads the body as JSON whatever its `Content-Type`, and it needs a JSON object with a `sku_id` that is a UUID string and a `quantity` that is an integer of 1 or more. Otherwise it returns 400 with the code `invalid_request`, and `details` names each invalid field. It ignores any other field, and stores the `sku_id` in lowercase.

A valid add then calls `GET /skus:batchGet` on `product` with the bearer token and the one `sku_id`. The SKU resolves when `product` answers 200 with a usable answer whose `items` hold an entry with that `sku_id`. Only then does the add store the line, with the entry's `shop_id`. When a usable answer holds no entry for the SKU, the add returns 422 with the code `unknown_sku`, which concerns the SKU of the request.

When `product` is down, rejects the call, or gives any other answer than 200, the add returns 502 with the code `product_unavailable`, because `cart` passes no `product` status through. When `product` answers 200 but the answer is unusable, the add returns 502 with the code `product_bad_response`, and it checks this before `unknown_sku`. An answer is unusable when its body has no `items` list, when an element of `items` has no `sku_id` string, when one `sku_id` appears more than once in `items`, or when the entry for the SKU has no `shop_id` string. A failed add leaves the Cart unchanged, and creates no Cart. `cart` logs each failed call once, at warning level, with the status or the transport error, and each unusable answer once, with the rule it broke.

Each call to `product`, from the add or from checkout, ends within 10 seconds of its start, counting every attempt, retry and wait. A call with no answer by then fails, and the add or the checkout returns 502 with the code `product_unavailable`. Within that limit, an attempt waits at most 2 seconds to connect and 2.5 seconds for the response. The client retries these failures up to twice, after waits of half a second and one second:

- a 408, 429, 500, 502, 503 or 504 response. The client ignores a `Retry-After` header.
- a timeout, a refused connection or a closed connection.

A refused connection therefore takes about 1.5 seconds to give a 502. If each attempt ends in the 2.5-second receive timeout, the 502 takes about 9 seconds. The client does not retry other failures, such as a 400, a 401 or a host name that does not resolve.

The service starts and reports healthy without `product`.

## Checkout publishes `purchase.submitted`

`POST /v1/users/{user_id}/cart/checkout` submits the user's Cart as a Purchase. It takes no body. It runs inside the Cart's process, as one call, so the lines it reads are the lines it submits, and an add or a checkout made while it runs waits for it to end. It calls `GET /skus:batchGet` on `product` once, with the `sku_id` of every line. It then checks, in this order, that `product`'s answer is usable, that `product` resolves every SKU, that the SKUs carry one currency, and that no line holds more than its SKU's `available_quantity`. Nothing holds the stock, so two Carts can both pass the check for the last unit (ADR-0005).

Checkout then generates a `purchase_id` and an envelope `id`, each a UUIDv7, and publishes one `purchase.submitted` message to the `fennel.events` exchange, with the routing key `purchase.submitted`. The message is persistent JSON. It carries the event envelope that `contracts/events.md` defines, with the envelope `id` as its `message_id`. Checkout returns 202 with the `purchase_id` only after the broker confirms the message. The Cart's process then stops, the user has no Cart, and the user's next add creates a new one.

The event's `user_id` is the path's `user_id`. Each line takes its `sku_id` and `quantity` from the Cart, and every other field from `product`'s answer, so the event holds a copy of what `product` said at checkout (ADR-0004).

This build defers three steps of the procedure in `docs/services/cart.md`. The shipping is zero, in the lines' currency, until checkout gets a quote from `POST /v1/shipping/quote` (roadmap item 34). The delivery address is a fixed placeholder until the buyer can set one (roadmap item 39). `cart` keeps no Purchase and no Cart row, so the Purchase exists only as its event, until `cart` persists the Purchase and deletes the Cart row in one transaction (roadmap item 32).

A checkout that returns anything but 202 leaves the Cart unchanged, so the buyer can retry it. Checkout returns 404 with the code `cart_not_found` when the user has no Cart. It returns 422 with `unknown_sku` when `product` does not resolve an SKU of the Cart, and 422 with `mixed_currency` when the SKUs carry more than one currency. It returns 409 with `insufficient_stock` when a line holds more than its SKU's `available_quantity`. `details` lists the `sku_id` of each SKU that an `unknown_sku` or an `insufficient_stock` concerns. `contracts/cart.openapi.yaml` gives every reply, with an example of each.

Checkout returns 502 with `product_unavailable` when the call to `product` fails. It returns 502 with `product_bad_response` when `product` answers 200 but the answer is unusable, by the add's rules for the body and its `items`. The answer is also unusable when the entry for an SKU of the Cart lacks a field that the event's line or the stock check needs, or holds one of the wrong type. Checkout checks the answer before it checks the Cart's lines, so no 409 or 422 rests on an answer that breaks the contract. `cart` logs the rule that an unusable answer broke, once, at warning level.

Checkout fails with 502 and a JSON body whose `code` is `broker_unavailable` when `cart` gets no confirm from the broker in time. The causes are a nack, no confirm within the wait described below, a publish that fails, no connection to the broker, too long a wait behind earlier publishes, and a `Cart.Broker` process that is not running or exits during the call. `cart` does not retry the publish. A retry of the checkout generates a new `purchase_id`, so if the broker took the first message, `order` receives two Purchases of one Cart. The outbox removes this case (roadmap item 33).

`cart` publishes one message at a time, on one channel, so a checkout can wait for its turn. It waits at most 6 seconds for its turn and its confirm together, and then returns 502. `cart` waits at most 5 seconds for the confirm. If the checkout has less than 5.5 seconds left, the wait is the time left less half a second, which `cart` keeps back to answer. If half a second or less is left when the checkout's turn comes, `cart` does not publish its message. With the 10 seconds for `product`, a checkout ends within about 16 seconds.

A 502 does not prove that the message did not reach the queue. The broker can take a message whose confirm comes too late, and a publish that blocks past the checkout's 6 seconds can still reach the broker. After a confirm timeout, `cart` keeps the channel, so a late nack for that message can fail the next checkout.

`cart` does not publish with the `mandatory` flag. If the exchange cannot route the message to a queue, the broker still confirms it, and checkout returns 202. The broker's definitions file declares the binding that routes it (ADR-0034).

The service starts and reports healthy without the broker. It connects in the background. After a failed attempt or a lost connection, it waits 2 seconds before the next attempt, and it keeps trying until a connection opens. It treats a lost channel as a lost connection. While there is no connection, checkout returns 502 at once, and does not wait for a reconnect.

`cart` logs each failed publish and each lost connection once, at warning level, with the reason. If a publish fails, or the broker confirms it, after its checkout gave up waiting, `cart` logs one warning, and the line says so. In a run of failed connection attempts, `cart` logs only the first. The add publishes nothing.

## Testing

1. Fetch the dependencies with `mix deps.get`.
2. Run `mix test`.

The tests call the router directly and start no listener, so they run while the container holds port 4000. They stub `product` with `Req.Test`, so they need no running `product`, and every stub that answers 200 serves the `SkuBatch` example it reads from `contracts/product.openapi.yaml`, with a value changed where a test needs it (ADR-0015). The tests shorten the 10-second limit on a call to `product` to 1 second, through `config/config.exs`.

Compose publishes no AMQP port on the host, so `mix test` cannot reach the broker. The tests put `Cart.FakeBroker` in place of RabbitMQ, and validate the published `data` against the schema they read from `contracts/events.md`. `tests/system/features/checkout.feature` proves delivery through the running stack.
