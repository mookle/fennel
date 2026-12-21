# product

The catalogue service, in Go. `docs/services/product.md` holds the design, and `contracts/product.openapi.yaml` holds the REST contract. Run every command below from `apps/product/` unless a step says otherwise.

## Running the service

Compose runs the service as `product`, and it listens on host port 8080, on loopback only (ADR-0033). The host port follows `FENNEL_PRODUCT_HOST_PORT`, which a worktree sets empty so that Docker picks a free port (`compose.yaml`), and `docker compose port product 8080` prints the address. From the repository root, start it with `docker compose up -d --build product`. Compose starts `product-db` first and waits until it is healthy.

The service reads its configuration from the environment, once, at start. A changed value takes a restart.

- `FENNEL_PRODUCT_DSN` points at the database. It is required.
- `FENNEL_PRODUCT_ADDR` is the listen address. It defaults to `:8080`.
- `FENNEL_PRODUCT_TOKEN_<CALLER>` holds the bearer token of one caller, and the rest of the name names the caller in lowercase. Each caller holds a token of its own (ADR-0033), and the service needs at least one. The start log lists the callers it accepts, and never the tokens.
- `FENNEL_PRODUCT_AMQP_URL` is the RabbitMQ URL, with the credentials of the `product` user, for example `amqp://product:product-password@rabbitmq:5672`. It is required, and the service refuses to start when it is unset, empty, only whitespace or not an AMQP URL. No log line holds its password.
- `FENNEL_PRODUCT_SEED` turns the demo catalogue on (see "Demo catalogue" below). It takes exactly `true` or `false`, and unset or empty means `false`. The service refuses to start on any other value.

`compose.yaml` sets a `dev` caller for calls by hand:

```sh
curl -s -H 'Authorization: Bearer dev-token' 'localhost:8080/v1/products?page_size=2'
```

If the tree publishes `product` on another port, as a worktree does, replace `localhost:8080` with the address that `docker compose port product 8080` prints. A request without an accepted token gets a 401.

## Consuming `order.accepted`

The service consumes `order.accepted` events from the queue `product.order.accepted` (`contracts/events.md`), one at a time. Each valid message lowers the stock of each of its lines' SKUs by the line's `quantity`, once for each `order_id`. The service logs each valid message at info level with its `event_id`, `event_type`, `order_id` and `purchase_id`, before it touches the stock.

`contracts/events.md`, "Consumer behaviour (`product`)", lists the checks that make a message valid. The service checks nothing else.

The service logs any other message at warning level, with the first check it fails as the reason, and rejects it without requeue, so the broker moves it to `product.order.accepted.dead-letter`.

For a valid message, one transaction records the `order_id` in `processed_events` and decrements `sku_stock.available_quantity` for each line, and the service acks the message once the transaction commits.

- When `processed_events` already holds the `order_id`, the message is a repeat. The transaction stores nothing, whatever the lines hold, and the service logs the repeat at info level as already handled and acks it.
- The decrement is unconditional, so the stored stock can go below zero (ADR-0005). `GET /v1/skus:batchGet` reports a value below zero as 0.
- When an SKU has no `sku_stock` row, the transaction creates one at minus the line's `quantity`.
- When an SKU does not exist, the transaction skips its line and decrements the others. The service logs the skipped line at warning level with the `order_id`, the `sku_id` and the `quantity`.
- When any write fails, or the transaction takes longer than 5 seconds, nothing is stored, and the service checks the database. When the database answers, the service logs the failure at warning level and rejects the message with a requeue, so the broker delivers it again. After 20 deliveries the broker dead-letters it.
- When the check fails, or takes longer than 2 seconds, the database is unreachable, and the service waits for it. It logs the start of the wait once at warning level, with the reason and the `order_id`, holds the message without an ack or a reject, and takes no other message. It checks the database again 2 seconds after each check ends, and logs nothing for a check that fails. Once a check succeeds, it logs the end of the wait at info level, rejects the message with a requeue, and carries on without a restart. An outage of the database then costs a message one delivery, not 20.

The service starts and serves without the broker. It connects in the background, and Compose does not make it wait for `rabbitmq` or start it, so from the repository root start the broker with `docker compose up -d rabbitmq`. While the broker is down the service tries again every two seconds. It logs each lost connection, and the first failed attempt in a run of failures, at warning level. On SIGTERM it stops taking messages and finishes the one in hand, its transaction and its ack or requeue included, while it drains the requests in flight. A shutdown does not cut the transaction short: the 5-second limit bounds it instead. A wait for the database ends at once, a check in progress included, and the service logs the end at info level and requeues the message. A write that fails after SIGTERM leads to no wait.

## Database

Compose runs the service's Postgres as `product-db` (ADR-0033). It listens on host port 54321, on loopback only, and the user, password and database are all `product`. The host port follows `FENNEL_PRODUCT_DB_HOST_PORT`, as the service's port follows its own variable, and `docker compose port product-db 5432` prints the address.

The binary embeds the migrations and applies them before it serves, so `docker compose up` brings a fresh volume up to date. To apply them without the service:

1. From the repository root, start the database with `docker compose up -d product-db`.
2. Apply the migrations with `goose -dir migrations postgres "postgres://product:product@localhost:54321/product" up`. If the tree publishes `product-db` on another port, as a worktree does, replace `localhost:54321` with the address that `docker compose port product-db 5432` prints.

The migrations use pressly/goose. If `goose --version` does not print a v3 version, install it with `go install github.com/pressly/goose/v3/cmd/goose@latest`.

The migrations hold schema only, and no migration inserts rows. The demo rows live in `seeds/`.

## Demo catalogue

`seeds/` holds the demo catalogue: two shops, each with one `active` product that carries one SKU. The values are those of the `SkuBatch` example in `contracts/product.openapi.yaml`, except that each SKU has a stock of 1000 and no options.

| Shop | Product | SKU code | Price | SKU id |
|---|---|---|---|---|
| `shop_42` | A Pretty necklace | `APN0MTS` | 24.0000 GBP | `019df244-fa20-72b6-a1cf-300ff7354d1d` |
| `shop_7` | Beeswax Wrap Set | `BWS0` | 12.5000 GBP | `019dfdbc-4f70-7952-bc65-165ee40433e7` |

To turn the seed on, set `FENNEL_PRODUCT_SEED` to `true`, as `compose.yaml` does. The service then applies it after the migrations and before it serves. The `goose` command above applies the schema only.

goose records each seed in its own version table, `goose_seed_version`, so a seed runs once for each database. A later start changes no row, so a changed stock quantity keeps its value, and an edit to an applied seed file does not reach that database. Setting the variable back to `false` removes nothing.

To get a fresh database on the Compose stack, run these from the repository root. They delete everything in the `product` database, and leave the other services' data alone.

1. Stop the service with `docker compose stop product`.
2. Drop and create the database with `docker compose exec product-db psql -U product -d postgres -c 'DROP DATABASE product WITH (FORCE)' -c 'CREATE DATABASE product'`.
3. Start the service with `docker compose up -d product`.

## Testing

`go test ./...` passes without a database or a broker. The tests that need Postgres read `FENNEL_PRODUCT_DSN`, and they skip when it is unset. `scripts/check.sh` starts `product-db` and sets the variable, so those tests run there.

To run the database tests:

1. Start the database, as above. The tests migrate their own schema, so the second step there is optional.
2. Run `FENNEL_PRODUCT_DSN=postgres://product:product@localhost:54321/product go test ./...`. If the tree publishes `product-db` on another port, replace `localhost:54321` in the same way.

A package whose tests need Postgres follows this protocol. `cmd/product` differs in the first and third points. Its tests check what the service does to a database at start, so each test creates an empty schema of its own, runs the start-up code in it, and drops it, with no fixture.

- `TestMain` creates a schema with a random name, runs the migrations into it, and loads the package's fixture from `testdata/`. It drops the schema when the run ends.
- Every connection the tests use sets `search_path` to that schema, so a test run never reads or writes the tables a developer works against, and two runs never see each other's rows.
- A fixture fixes its ids and its timestamps, so a test can assert an exact page and an exact order. A test names a row by its fixture id rather than by its position.
- Test data lives in the fixture, never in a migration.
- A test that writes must not change what another test reads. Give it its own rows, or its own transaction that it rolls back.

`internal/pgtest` creates, migrates and loads such a schema, and `internal/catalogue`, `internal/inventory` and `internal/consumer` use it.

A run that dies before `TestMain` returns leaves its schema behind. List the leftovers with `SELECT nspname FROM pg_namespace WHERE nspname LIKE '%_test_%'`, and drop each one with `DROP SCHEMA <name> CASCADE`.
