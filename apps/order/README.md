# order

The Order service, in Elixir, with Bandit and Plug for HTTP and Ecto on its own Postgres. `docs/services/order.md` holds the design. At this stage the service has no tables and does no domain work: it neither consumes nor publishes messages. Run every command below from `apps/order/` unless a step says otherwise.

## Running the service

Compose runs the service as `order`, and it listens on host port 4001, on loopback only (ADR-0033). The host port follows `FENNEL_ORDER_HOST_PORT`, which a worktree sets empty so that Docker picks a free port (`compose.yaml`), and `docker compose port order 4001` prints the address. From the repository root, start it with `docker compose up -d --build order`. Compose starts `order-db` first and waits until it accepts connections, and starts no other service.

The image runs a `mix release`. The service reads its configuration from the environment, once, at start. A changed value takes a restart.

- `FENNEL_ORDER_PORT` is the listen port. It defaults to `4001`.
- `FENNEL_ORDER_DSN` is the URL of the `order` database. Compose sets it to `postgres://order:order@order-db:5432/order`.

The release refuses to start if `FENNEL_ORDER_DSN` is unset or empty, and its error names the variable. A value of only whitespace counts as empty. `mix test` does not read it.

At start, the release runs every pending migration in `priv/repo/migrations` before it takes a request. The release picks up a new migration file there with no other change. The directory holds no migrations yet, so a start creates only the `schema_migrations` table. If the database does not answer at start, the release exits non-zero with an error that says it cannot reach the database.

`GET /healthz` reports whether the service can reach its database. It takes no token:

```sh
curl -s localhost:4001/healthz
```

If the tree publishes `order` on another port, as a worktree does, replace `localhost:4001` with the address that `docker compose port order 4001` prints.

While the database answers, the response is 200 with `{"status":"ok"}`. While it does not, the response is 503 with `{"status":"unavailable"}`, within about 2 seconds. The service reconnects on its own, so `/healthz` returns 200 again once the database is back, without a restart. The reconnect can lag by about 30 seconds, because the service keeps the default backoff of `DBConnection`.

Compose probes the same endpoint as the `order` healthcheck, so `docker compose ps` shows the service as healthy while it reaches its database.

To run the service without Docker:

1. Start the database from the repository root with `docker compose up -d --wait order-db`.
2. Fetch the dependencies with `mix deps.get`.
3. Start the service with `MIX_ENV=prod mix run --no-halt`, with `FENNEL_ORDER_DSN` set to `postgres://order:order@localhost:54322/order`. If the tree publishes `order-db` on another port, as a worktree does, replace `localhost:54322` with the address that `docker compose port order-db 5432` prints.

If the `order` container holds port 4001, set `FENNEL_ORDER_PORT` to another port. `config/runtime.exs` reads `FENNEL_ORDER_DSN` only in the `prod` environment, so in the `dev` environment the service has no database URL and does not start.

## Testing

`mix test` needs `order-db`, which Compose publishes on `127.0.0.1:54322`. The host port follows `FENNEL_ORDER_DB_HOST_PORT`, as the service's port follows its own variable. A test runs a query through `Order.Repo`, and it fails when the database is not reachable.

`mix test` reads the database URL from `FENNEL_ORDER_TEST_DSN`. Unset, the URL is `postgres://order:order@127.0.0.1:54322/order`, which reaches the `order-db` of a tree with the default ports. An empty value does not fall back to that URL. A worktree publishes `order-db` on a port Docker picks, so there the variable must name that port.

1. Start the database from the repository root with `docker compose up -d --wait order-db`.
2. Fetch the dependencies with `mix deps.get`.
3. If the tree publishes `order-db` on a port other than 54322, set `FENNEL_ORDER_TEST_DSN` to `postgres://order:order@$(docker compose port order-db 5432)/order`.
4. Run `mix test`.

The tests call the router directly and start no listener, so they run while the container holds port 4001. Each test that reaches the database runs in an Ecto SQL sandbox transaction, which rolls back, so a test leaves no rows behind. The test run does not migrate the database, so a test sees only the tables that the database already holds.
