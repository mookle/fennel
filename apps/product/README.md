# product

The catalogue service, in Go. `docs/services/product.md` holds the design, and `contracts/product.openapi.yaml` holds the REST contract. Run every command below from `apps/product/` unless a step says otherwise.

## Running the service

Compose runs the service as `product`, and it listens on host port 8080, on loopback only (ADR-0033). The host port follows `FENNEL_PRODUCT_HOST_PORT`, which a worktree sets empty so that Docker picks a free port (`compose.yaml`), and `docker compose port product 8080` prints the address. From the repository root, start it with `docker compose up -d --build product`. Compose starts `product-db` first and waits until it is healthy.

The service reads its configuration from the environment, once, at start. A changed value takes a restart.

- `FENNEL_PRODUCT_DSN` points at the database. It is required.
- `FENNEL_PRODUCT_ADDR` is the listen address. It defaults to `:8080`.
- `FENNEL_PRODUCT_TOKEN_<CALLER>` holds the bearer token of one caller, and the rest of the name names the caller in lowercase. Each caller holds a token of its own (ADR-0033), and the service needs at least one. The start log lists the callers it accepts, and never the tokens.

`compose.yaml` sets a `dev` caller for calls by hand:

```sh
curl -s -H 'Authorization: Bearer dev-token' 'localhost:8080/v1/products?page_size=2'
```

If the tree publishes `product` on another port, as a worktree does, replace `localhost:8080` with the address that `docker compose port product 8080` prints. A request without an accepted token gets a 401.

## Database

Compose runs the service's Postgres as `product-db` (ADR-0033). It listens on host port 54321, on loopback only, and the user, password and database are all `product`. The host port follows `FENNEL_PRODUCT_DB_HOST_PORT`, as the service's port follows its own variable, and `docker compose port product-db 5432` prints the address.

The binary embeds the migrations and applies them before it serves, so `docker compose up` brings a fresh volume up to date. To apply them without the service:

1. From the repository root, start the database with `docker compose up -d product-db`.
2. Apply the migrations with `goose -dir migrations postgres "postgres://product:product@localhost:54321/product" up`. If the tree publishes `product-db` on another port, as a worktree does, replace `localhost:54321` with the address that `docker compose port product-db 5432` prints.

The migrations use pressly/goose. If `goose --version` does not print a v3 version, install it with `go install github.com/pressly/goose/v3/cmd/goose@latest`.

The migrations hold schema only. No migration inserts rows, so a migrated database starts empty.

## Testing

`go test ./...` passes without a database. The tests that need Postgres read `FENNEL_PRODUCT_DSN`, and they skip when it is unset.

To run the database tests:

1. Start the database, as above. The tests migrate their own schema, so the second step there is optional.
2. Run `FENNEL_PRODUCT_DSN=postgres://product:product@localhost:54321/product go test ./...`. If the tree publishes `product-db` on another port, replace `localhost:54321` in the same way.

A package whose tests need Postgres follows this protocol:

- `TestMain` creates a schema with a random name, runs the migrations into it, and loads the package's fixture from `testdata/`. It drops the schema when the run ends.
- Every connection the tests use sets `search_path` to that schema, so a test run never reads or writes the tables a developer works against, and two runs never see each other's rows.
- A fixture fixes its ids and its timestamps, so a test can assert an exact page and an exact order. A test names a row by its fixture id rather than by its position.
- Test data lives in the fixture, never in a migration.
- A test that writes must not change what another test reads. Give it its own rows, or its own transaction that it rolls back.

A run that dies before `TestMain` returns leaves its schema behind. List the leftovers with `SELECT nspname FROM pg_namespace WHERE nspname LIKE '%_test_%'`, and drop each one with `DROP SCHEMA <name> CASCADE`.
