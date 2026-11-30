# cart

The Cart service, in Elixir, with Bandit and Plug for HTTP. `docs/services/cart.md` holds the design. Run every command below from `apps/cart/` unless a step says otherwise.

## Running the service

Compose runs the service as `cart`, and it listens on host port 4000, on loopback only (ADR-0033). From the repository root, start it with `docker compose up -d --build cart`. The service does not wait for any other service, so it starts alone, without `product`.

The image runs a `mix release`. The service reads its configuration from the environment, once, at start. A changed value takes a restart.

- `FENNEL_CART_PORT` is the listen port. It defaults to `4000`.
- `FENNEL_CART_PRODUCT_URL` is the base URL of the `product` API. Compose sets it to `http://product:8080/v1`.
- `FENNEL_CART_PRODUCT_TOKEN` is the bearer token `cart` presents to `product`. Compose sets it from the same value it gives `product` as `FENNEL_PRODUCT_TOKEN_CART`.

The release refuses to start if `FENNEL_CART_PRODUCT_URL` or `FENNEL_CART_PRODUCT_TOKEN` is unset or empty, and its error names the variable. A value of only whitespace counts as empty. `mix test` needs neither.

`GET /healthz` reports that the service is up. It takes no token:

```sh
curl -s localhost:4000/healthz
```

The response is `{"status":"ok"}`.

Compose probes the same endpoint as the `cart` healthcheck, so `docker compose ps` shows the service as healthy once it answers.

To run the service without Docker:

1. Fetch the dependencies with `mix deps.get`.
2. Start the service with `MIX_ENV=prod mix run --no-halt`, with `FENNEL_CART_PRODUCT_URL` and `FENNEL_CART_PRODUCT_TOKEN` set.

For a `product` that Compose runs, the URL is `http://localhost:8080/v1`. `config/runtime.exs` reads the two variables only in the `prod` environment. In the `dev` environment the service starts, but adding a CartItem returns 500.

## Calls to product

Adding a CartItem, `POST /v1/carts/{id}/items`, calls `GET /skus:batchGet` on `product` with the request's `sku_id` and the bearer token, and ignores the response body. When `product` answers 200, the add echoes `sku_id` and `quantity` as before. When `product` is down, rejects the call or gives any other answer than 200, the add fails with 502 and a JSON body whose `code` is `product_unavailable`. A 400 from `product` for a bad `sku_id` also gives 502, because `cart` passes no `product` status through. `cart` logs each failed call once, at warning level, with the status or the transport error.

The client keeps Req's default retries and timeouts. It retries these failures up to three times, after waits of about 1, 2 and 4 seconds:

- a 408, 429, 500, 502, 503 or 504 response. A `Retry-After` header on a 429 or a 503 sets the wait instead.
- a timeout, a refused connection or a closed connection.

A refused connection therefore takes about 7 seconds to give a 502. If each attempt ends in Req's 15-second receive timeout, the 502 takes about 67 seconds. The client does not retry other failures, such as a 400, a 401 or a host name that does not resolve.

Creating a Cart and checkout call nothing, and the service starts and reports healthy without `product`.

## Testing

1. Fetch the dependencies with `mix deps.get`.
2. Run `mix test`.

The tests call the router directly and start no listener, so they run while the container holds port 4000. They stub `product` with `Req.Test`, so they need no running `product`, and the stub that answers 200 serves the `SkuBatch` example it reads from `contracts/product.openapi.yaml` (ADR-0015).
