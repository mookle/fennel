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

For a `product` that Compose runs, the URL is `http://localhost:8080/v1`. If the tree publishes `product` on another port, as a worktree does, replace `localhost:8080` with the address that `docker compose port product 8080` prints. Compose publishes no AMQP port on the host, so a service outside Docker cannot reach the Compose `rabbitmq`, and its checkout returns 502. `config/runtime.exs` reads the three variables only in the `prod` environment. In the `dev` environment the service starts, but adding a CartItem returns 500, and checkout returns 502.

## Calls to product

Adding a CartItem, `POST /v1/carts/{id}/items`, calls `GET /skus:batchGet` on `product` with the request's `sku_id` and the bearer token, and ignores the response body. When `product` answers 200, the add echoes `sku_id` and `quantity` as before. When `product` is down, rejects the call or gives any other answer than 200, the add fails with 502 and a JSON body whose `code` is `product_unavailable`. A 400 from `product` for a bad `sku_id` also gives 502, because `cart` passes no `product` status through. `cart` logs each failed call once, at warning level, with the status or the transport error.

The client keeps Req's default retries and timeouts. It retries these failures up to three times, after waits of about 1, 2 and 4 seconds:

- a 408, 429, 500, 502, 503 or 504 response. A `Retry-After` header on a 429 or a 503 sets the wait instead.
- a timeout, a refused connection or a closed connection.

A refused connection therefore takes about 7 seconds to give a 502. If each attempt ends in Req's 15-second receive timeout, the 502 takes about 67 seconds. The client does not retry other failures, such as a 400, a 401 or a host name that does not resolve.

Creating a Cart and checkout do not call `product`, and the service starts and reports healthy without `product`.

## Checkout publishes `purchase.submitted`

Checkout, `POST /v1/carts/{id}/checkout`, publishes one `purchase.submitted` message to the `fennel.events` exchange, with the routing key `purchase.submitted`, and returns 202 with the fixed `purchase_id` only after the broker confirms it. The message is persistent JSON. It carries the event envelope that `contracts/events.md` defines, with the envelope `id` as its `message_id`. The `data` is fixed at this stage, whatever the cart: two lines from two shops and their shipping, copied from the `SkuBatch` and `ShippingQuote` examples in `contracts/product.openapi.yaml`.

Checkout fails with 502 and a JSON body whose `code` is `broker_unavailable` when `cart` gets no confirm from the broker in time. The causes are a nack, no confirm within the wait described below, a publish that fails, no connection to the broker, too long a wait behind earlier publishes, and a `Cart.Broker` process that is not running or exits during the call. `cart` does not retry the publish.

`cart` publishes one message at a time, on one channel, so a checkout can wait for its turn. It waits at most 6 seconds for its turn and its confirm together, and then returns 502. `cart` waits at most 5 seconds for the confirm. If the checkout has less than 5.5 seconds left, the wait is the time left less half a second, which `cart` keeps back to answer. If half a second or less is left when the checkout's turn comes, `cart` does not publish its message.

A 502 does not prove that the message did not reach the queue. The broker can take a message whose confirm comes too late, and a publish that blocks past the checkout's 6 seconds can still reach the broker. After a confirm timeout, `cart` keeps the channel, so a late nack for that message can fail the next checkout.

`cart` does not publish with the `mandatory` flag. If the exchange cannot route the message to a queue, the broker still confirms it, and checkout returns 202. The broker's definitions file declares the binding that routes it (ADR-0034).

The service starts and reports healthy without the broker. It connects in the background. After a failed attempt or a lost connection, it waits 2 seconds before the next attempt, and it keeps trying until a connection opens. It treats a lost channel as a lost connection. While there is no connection, checkout returns 502 at once, and does not wait for a reconnect.

`cart` logs each failed publish and each lost connection once, at warning level, with the reason. If a publish fails, or the broker confirms it, after its checkout gave up waiting, `cart` logs one warning, and the line says so. In a run of failed connection attempts, `cart` logs only the first. Creating a Cart and adding a CartItem publish nothing.

## Testing

1. Fetch the dependencies with `mix deps.get`.
2. Run `mix test`.

The tests call the router directly and start no listener, so they run while the container holds port 4000. They stub `product` with `Req.Test`, so they need no running `product`, and the stub that answers 200 serves the `SkuBatch` example it reads from `contracts/product.openapi.yaml` (ADR-0015).

Compose publishes no AMQP port on the host, so `mix test` cannot reach the broker. The tests put `Cart.FakeBroker` in place of RabbitMQ, and validate the published `data` against the schema they read from `contracts/events.md`. `tests/acceptance/007-cart-publishes-on-checkout.test.sh` proves delivery through the running stack.
