# Task: The `order` Mix project, with its own Postgres, in Compose

Roadmap item 10. Create the Mix project under `apps/order`, with an HTTP server for `/healthz`, an Ecto repo on its own Postgres, a Dockerfile, and `order` and `order-db` entries in `compose.yaml`. `order` holds no tables yet and does no domain work. It neither consumes nor publishes messages.

"The release" means the `mix release` that the `order` image runs. "The DSN" means the value of `FENNEL_ORDER_DSN`.

## Outcome
1. `docker compose build order` exits 0 from the repository root.
2. `docker compose up -d --wait order` exits 0, and both `order` and `order-db` report healthy.
3. `GET http://127.0.0.1:4001/healthz` returns 200, with `Content-Type: application/json` and the body `{"status":"ok"}`, to a request with no `Authorization` header.
4. In `docker compose config`, `order` publishes only container port 4001, on host IP `127.0.0.1` and host port 4001, and `order-db` publishes only container port 5432, on host IP `127.0.0.1` and host port 54322.
5. `docker compose exec order id -u` prints a user id other than `0`.
6. After `order` starts, the `order` database in `order-db` holds the table `schema_migrations`, and no other table in the `public` schema.
7. While the database is unreachable, `/healthz` returns 503 with `Content-Type: application/json` and the body `{"status":"unavailable"}`, and the Compose healthcheck reports `order` unhealthy.
8. When the database becomes reachable again, `/healthz` returns 200 without a restart of `order`.
9. The release exits non-zero, with an error that says it cannot reach the database, when the database is unreachable at start.
10. The release refuses to start when `FENNEL_ORDER_DSN` is unset, empty or only whitespace, and its error names the variable.
11. `mix test` in `apps/order` runs a test that executes a query through `Order.Repo` against `order-db`, and that test fails when `order-db` is not reachable.
12. `docker compose up -d --wait order` starts no service other than `order` and `order-db`.

## Judged criteria
- The project follows `apps/cart`: the Dockerfile has the same build and runtime stages, base images and comments on each non-obvious line, the image runs a `mix release` as an unprivileged user, the port is read in `config/runtime.exs`, and `/healthz` sits outside any versioned path.
- `apps/order/README.md` covers running the service and the tests in the structure of `apps/cart/README.md`, including that `mix test` needs `order-db` and how to start it, and follows `docs/AUTHORING.md`.
- The `order` and `order-db` entries in `compose.yaml` mirror `product` and `product-db`, with comments that say why `order` waits for `order-db`, why `/healthz` checks the database, and why the database port is published.
- Migrations run from a release module at start, before the HTTP server takes a request, so a later task adds a migration file and nothing else.
- `order` has no module, dependency or config that names `cart`, `product` or RabbitMQ (ADR-0014).

## Out of scope
- Any table, schema or migration file (items 23 and 24).
- An empty or placeholder migration (user, planning).
- AMQP, a consumer or a publisher, the `amqp` or Broadway dependency, broker credentials, or a `depends_on` on `rabbitmq` (item 11).
- Any route other than `/healthz`, and any auth.
- Any change under `apps/cart` or `apps/product`, or to the `cart`, `product`, `product-db` or `rabbitmq` entries in `compose.yaml`.
- Credo and Dialyzer.
- Stopping, restarting or reconfiguring a Compose service, or removing a volume, in the acceptance test.

## Facts
- `/healthz` on Bandit and Plug, as in `cart`, for consistency, although `order` has no other HTTP route until item 34 (user, planning). It listens on port 4001 in the container, read from `FENNEL_ORDER_PORT` with a default of `4001`, and Compose publishes it on `127.0.0.1:4001` (planning).
- `/healthz` reports unhealthy when the database is unreachable (user, planning). It checks with a query through `Order.Repo`, such as `SELECT 1`, bounded so the probe answers within the Compose healthcheck's timeout.
- Ecto SQL and Postgrex, with one repo, `Order.Repo` (user, planning).
- The release runs the migrations at start, as `product` does with goose (`apps/product/cmd/product/main.go`). With no migration files, that creates only `schema_migrations` (user, planning). If it cannot reach the database at start, it exits non-zero, as `product` does, and Compose's `depends_on` with `condition: service_healthy` on `order-db` keeps that from happening in normal use.
- The database URL comes from `FENNEL_ORDER_DSN`, after `FENNEL_PRODUCT_DSN`. Compose sets it to `postgres://order:order@order-db:5432/order` (planning; `compose.yaml`).
- `order-db` is `postgres:18` with database, user and password all `order`, a named volume `order-db-data` mounted at `/var/lib/postgresql`, a `pg_isready` healthcheck, and host port `127.0.0.1:54322`, as `product-db` has on 54321 (user, planning; `compose.yaml`).
- `mix test` needs `order-db` running, and a test proves the repo reaches it (user, planning). The test config points at `127.0.0.1:54322` and uses the Ecto SQL sandbox, so a test leaves no rows behind.
- `scripts/check.sh` does not run anything for `apps/order` yet. The user adds a block that mirrors the `apps/cart` one and starts `order-db` before `mix test` (planning).
- Use the same Elixir, Erlang and Debian images as `apps/cart/Dockerfile` (planning).
- `docs/services/order.md` holds the design.
- Line 7 cannot stop `order-db`. The acceptance test may run its own Postgres container and a `fennel-order` container on the network `fennel_default`, stop that Postgres, and remove both containers afterwards, as `tests/acceptance/005-cart-calls-product-on-add.test.sh` runs its own `cart` container. Line 9 runs a `fennel-order` container with a DSN at which nothing listens.
- Line 6 may read the tables with `docker compose exec order-db psql -U order -d order`.
- The acceptance test is `tests/acceptance/008-order-project.test.sh`, and it follows `tests/acceptance/README.md`.
- Task 007 runs in parallel and edits the `cart` entry in `compose.yaml`. Keep this task's changes to the new `order` and `order-db` entries, the `volumes` list and the file's header comment.

## Revisions

### r001
Refs: L-006
- `scripts/check.sh` has been updated. Engineer must recheck their work against the current version.

### r002
Refs: L-007
- `scripts/check.sh` has been updated. Engineer must recheck their work against the current version.
