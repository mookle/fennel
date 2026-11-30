# Task: `cart` calls `product` on add

Roadmap item 8. On `POST /v1/carts/{id}/items`, `cart` calls `GET /v1/skus:batchGet` on `product` with its bearer token, so the add proves the token and the Compose network. The add stays a facade: on success it returns the same echo as now, and it ignores the payload. When the call fails for any reason, the add returns 502.

"Add" means `POST /v1/carts/{id}/items`. "The configured URL" and "the configured token" mean the values of `Application.fetch_env!(:cart, :product_url)` and `:product_token` (task 004). "A failed call" means any outcome of the call other than a 200 response from `product`.

## Outcome
1. On add, `cart` sends `GET <configured URL>/skus:batchGet` with exactly one `sku_ids` query parameter, whose value is the request's `sku_id`.
2. That request carries the header `Authorization: Bearer <configured token>`.
3. When `product` answers 200, add returns 201 with a JSON body whose `sku_id` and `quantity` equal the values sent, as before this task. This holds whatever the 200 body's `items` and `missing` hold.
4. When `product` answers 401, add returns 502.
5. When `product` answers 400, add returns 502. This covers an add whose `sku_id` is missing or is not a UUID, and `cart` itself still does no validation.
6. When `product` keeps answering 500, add returns 502.
7. When no connection to the configured URL can be made, add returns 502.
8. Every 502 from add has `Content-Type: application/json` and a body with the string fields `code` and `message`, and `code` is `product_unavailable`.
9. No 502 body contains the configured token.
10. `POST /v1/carts` and `POST /v1/carts/{id}/checkout` send no request to `product`, and keep their status codes and bodies.
11. With the Compose stack up (`docker compose up -d --wait product cart`), add on `http://127.0.0.1:4000` with `{"sku_id":"<uuid>","quantity":2}` returns 201 with the echo.
12. A `cart` container on the Compose network, with the Compose URL of `product` and a token that `product` does not accept, returns 502 on add.
13. A `cart` container with a token that `product` accepts and a URL at which nothing listens returns 502 on add.
14. `cart` still starts and passes its healthcheck while `product` is not running.

## Judged criteria
- `contracts/cart.openapi.yaml` declares the 502 response on add, with an error schema whose required fields are `code` and `message`, and with an example. The `info.description` and the add operation's description say that add calls `product` and returns 502 when that call fails. The rest of the contract still describes the facade accurately.
- The unit tests that stub a 200 from `product` use the `SkuBatch` example that they extract from `contracts/product.openapi.yaml` at test time. Nothing transcribes it by hand (ADR-0015).
- The one place in the code that calls `product` is a client module separate from `Cart.Router`, so item 20 can put the `Product.Client` behaviour in front of it without changing the router's HTTP handling.
- `cart` logs each failed call once, at warning level or above, with the status or the transport error. The log line never contains the token.
- The `Cart.Router` moduledoc and `apps/cart/README.md` say that add calls `product`, and that add fails with 502 when `product` is down or rejects the call.

## Out of scope
- The `Product.Client` behaviour and Mox. They arrive with item 20, which has logic to test.
- Reading the 200 payload: `shop_id`, `missing`, `available_quantity` or prices (item 20).
- Validating `sku_id` or `quantity` in `cart`, or any status other than 201 and 502 from add.
- Calling `product` from create or checkout (item 21).
- Setting Req's timeouts or retries, a circuit breaker, or any caching.
- A Compose `depends_on` or healthcheck between `cart` and `product`.
- Any change to `apps/product` or `contracts/product.openapi.yaml`.
- Docs under `docs/`. `docs/services/cart.md` already describes the target.
- Stopping, restarting or reconfiguring the Compose `product` or `cart` services in the acceptance test.

## Facts
- The HTTP client is Req, with `Req.Test` for the unit tests (`docs/services/cart.md`, "Product API dependency"; user, planning).
- Leave Req's default receive timeout and retries alone. A GET that meets a transport error or a 5xx is retried 3 times, after waits of 1, 2 and 4 seconds, so the 502 in lines 6, 7 and 13 arrives after about 7 seconds. That cost is accepted. A 400 or a 401 is not retried (user, planning).
- Every failed call gives 502, including a 400 from `product` for a bad `sku_id`. `cart` passes no `product` status through to the buyer (user, planning).
- The test stubs must make line 6 deterministic and quick. A stub may answer 500 to every attempt, and the tests may shorten the retry waits through test-only config, but the release must use Req's defaults.
- Extracting the `SkuBatch` example needs a YAML parser in the tests. A test-only dependency for it is acceptable (ADR-0015, Consequences: "a small amount of tooling to extract examples").
- `config/runtime.exs` sets `:product_url` and `:product_token` only under `:prod`, and `scripts/check.sh` runs `mix test` with both variables unset. The test config must supply its own values (task 004; `scripts/check.sh`).
- The existing tests in `apps/cart/test/cart/router_test.exs` call add directly. After this task they need a stubbed `product`, and their assertions stand.
- Lines 12 and 13 run the `fennel-cart` image with `docker run`, joined to the Compose network `fennel_default` and published on a loopback port other than 4000, so the developer's running stack is untouched. For line 13, a URL such as `http://127.0.0.1:1/v1` inside the container refuses connections. The container is removed afterwards. This follows `tests/acceptance/004-cart-product-token.test.sh`, which never runs `docker compose down` (planning).
- The acceptance test is `tests/acceptance/005-cart-calls-product-on-add.test.sh`, and it follows `tests/acceptance/README.md`.
- The `product` facade returns the fixed `SkuBatch` example for any valid `sku_ids` (task 003), so line 11 passes with any UUID.
- Error bodies in `contracts/product.openapi.yaml` use the `Error` schema (`code`, `message`, optional `details`). The cart contract defines its own schema with the same shape and does not `$ref` across files (planning).
- Compose names the network `fennel_default`, because `compose.yaml` sets `name: fennel`.

## Revisions
