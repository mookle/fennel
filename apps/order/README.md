# order

The Order service, in Elixir, with Bandit and Plug for HTTP, Ecto on its own Postgres, and Broadway on RabbitMQ. `docs/services/order.md` holds the design. Run every command below from `apps/order/` unless a step says otherwise.

The service consumes `purchase.submitted` from the queue `order.purchase.submitted`. For each valid message it creates one Order per shop of the Purchase, runs the acceptance policy on each, and publishes one `order.accepted` to `fennel.events` for each accepted Order. `contracts/events.md` defines both events, and holds the procedure step by step.

- In one transaction, `order` records the `purchase_id` in `processed_events`, and creates each Order with its OrderSku snapshots and a `placed` status. Either every row commits or none does. If `processed_events` holds the `purchase_id` already, the message is a redelivery, and the transaction stores nothing, whatever the message holds.
- The acceptance policy then runs on each Order of the Purchase that is still `placed`, each in a transaction of its own. In this build it accepts every Order. `Order.Transition` holds the only changes an Order's status can take: from `placed` to `accepted`, `rejected` or `cancelled`.
- `order` publishes one `order.accepted` for each Order of the Purchase that is `accepted`, built from the stored rows. Its `data.accepted_at` and its `occurred_at` both give the time stored on the Order's `accepted` row, and only its envelope `id` is new on each publish.
- A redelivery publishes the `order.accepted` of the Purchase's accepted Orders again, with the same `data`, after accepting any Order a crash left `placed`. If it did not, an `order.accepted` whose publish failed after the commit would be lost for good, because the requeued message would meet the dedupe. `product` dedupes `order.accepted` on `order_id`, so the second publish is safe.
- `order` acks a message once the broker has confirmed every `order.accepted` of it, and at once when the policy accepts no Order. When a publish fails, is nacked, or gets no confirm within 5 seconds, it returns the message to the queue with a requeue, with no check of the database, and the rows stored so far stay. While it has no connection to publish on, it waits up to 5 seconds for one first. A message that keeps failing reaches the delivery limit and is dead-lettered (`contracts/events.md`).
- When a read or a write for a message fails, `order` checks the database. When the database answers, it returns the message to the queue with a requeue at once.
- When the check fails, or takes longer than 2 seconds, the database is unreachable, and `order` waits for it. It logs the start of the wait once at warning level, with the reason and the `purchase_id`, holds the message without an ack or a reject, takes no other message, and checks the database again 2 seconds after each check ends. Once a check succeeds, it logs the end of the wait at info level, returns the message to the queue with a requeue, and carries on, without a restart. An outage then costs the message one delivery. RabbitMQ by default closes a channel that holds a message unacked for 30 minutes, so a longer outage costs one delivery for each closure.
- On SIGTERM, the wait ends at once, and the message goes back to the queue. A database failure while `order` shuts down starts no wait, and `order` then returns the messages it has already fetched without a read or a write. So that the container exits before Docker's stop timeout, the supervisor kills each database connection at once on shutdown (`config/config.exs`).
- A message that is not valid is logged at warning level with the reason and up to the first 200 bytes of its body. `order` stores and publishes nothing for it, and rejects it without requeue, so the broker dead-letters it to `order.purchase.submitted.dead-letter`. The reason names the first check that fails.
- `order` logs each valid message it consumes at info level, with the envelope `id`, `type` and `data.purchase_id`.

A message is valid when all of these hold:

- It is a JSON envelope with `type` `purchase.submitted` and an object `data`.
- `data` satisfies the `purchase.submitted` data schema in `contracts/events.md`: every required field is present and of its type, `lines` holds at least one entry, and each `quantity` is an integer of at least 1. An optional field may be absent, but not null. Unknown keys are ignored.
- `purchase_id` and each `sku_id`, in `lines` and in `shipping.lines`, is a lowercase UUID. `user_id` and `shop_id` may be any string.
- `unit_price`, `shipping.total` and each shipping `cost` is an unsigned decimal string with exactly four places that fits `NUMERIC(15,4)`.
- `currency` and `shipping.currency` are three capital letters, and each line's `currency` is `shipping.currency`, since an OrderSku holds one currency for its price and its shipping cost.
- No `sku_id` appears twice in `lines`, and `shipping.lines` holds exactly one entry for each `sku_id` of `lines`, and no other.

`order` declares and binds nothing on the broker. The broker loads the exchanges and queues from `rabbitmq/definitions.json` (ADR-0034).

## Running the service

Compose runs the service as `order`, and it listens on host port 4001, on loopback only (ADR-0033). The host port follows `FENNEL_ORDER_HOST_PORT`, which a worktree sets empty so that Docker picks a free port (`compose.yaml`), and `docker compose port order 4001` prints the address. From the repository root, start it with `docker compose up -d --build order`. Compose starts `order-db` first and waits until it accepts connections, and starts no other service.

The image runs a `mix release`. The service reads its configuration from the environment, once, at start. A changed value takes a restart.

- `FENNEL_ORDER_PORT` is the listen port. It defaults to `4001`.
- `FENNEL_ORDER_DSN` is the URL of the `order` database. Compose sets it to `postgres://order:order@order-db:5432/order`.
- `FENNEL_ORDER_AMQP_URL` is the URL of the broker, with the credentials of the `order` user. Compose sets it to `amqp://order:order-password@rabbitmq:5672`. The password is the one the comment beside `rabbitmq` in `compose.yaml` lists.

The release refuses to start if `FENNEL_ORDER_DSN` or `FENNEL_ORDER_AMQP_URL` is unset, if any of the three variables above is empty, or if `FENNEL_ORDER_PORT` is not a port number from 1 to 65535. Its error names the variable. A value of only whitespace counts as empty. `mix test` needs none of them.

`order` starts without the broker. Compose does not make it wait for `rabbitmq`, and `/healthz` does not depend on the broker. The service connects in the background on two connections, one to consume and one to publish, which the management UI lists as `order consumer` and `order publisher`. After a lost connection it connects again without a restart. Each connection logs its loss once and, in a run of failed attempts, only the first, so a broker that stays down does not flood the log. `order` also logs each failed publish once. These lines are at warning level and give the reason. No log line holds the password.

At start, the release runs every pending migration in `priv/repo/migrations` before it takes a request. The release picks up a new migration file there with no other change. The migrations create the tables `orders`, `order_skus`, `order_status_history` and `processed_events`, and each says in a comment what its table holds. If the database does not answer at start, the release exits non-zero with an error that says it cannot reach the database.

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
3. Start the service with `MIX_ENV=prod mix run --no-halt`, with `FENNEL_ORDER_DSN` set to `postgres://order:order@localhost:54322/order` and `FENNEL_ORDER_AMQP_URL` set to `amqp://order:order-password@localhost:5672`. If the tree publishes `order-db` on another port, as a worktree does, replace `localhost:54322` with the address that `docker compose port order-db 5432` prints.

If the `order` container holds port 4001, set `FENNEL_ORDER_PORT` to another port. `config/runtime.exs` reads `FENNEL_ORDER_DSN` and `FENNEL_ORDER_AMQP_URL` only in the `prod` environment, so in the `dev` environment the service has no database URL and does not start. Port 5672 is not published on the host, so a service run this way does not reach the broker either.

## Testing

`mix test` needs `order-db`, which Compose publishes on `127.0.0.1:54322`. The host port follows `FENNEL_ORDER_DB_HOST_PORT`, as the service's port follows its own variable. The run fails at once when the database is not reachable.

`mix test` reads the database URL from `FENNEL_ORDER_TEST_DSN`. Unset, the URL is `postgres://order:order@127.0.0.1:54322/order`, which reaches the `order-db` of a tree with the default ports. An empty value does not fall back to that URL. A worktree publishes `order-db` on a port Docker picks, so there the variable must name that port.

1. Start the database from the repository root with `docker compose up -d --wait order-db`.
2. Fetch the dependencies with `mix deps.get`.
3. If the tree publishes `order-db` on a port other than 54322, set `FENNEL_ORDER_TEST_DSN` to `postgres://order:order@$(docker compose port order-db 5432)/order`.
4. Run `mix test`.

`mix test` cannot reach the broker, since Compose does not publish port 5672 on the host. The tests run the consumer on `Broadway.DummyProducer`, and put stand-ins for the broker behind the publisher and the consumer's connection, so no test needs `FENNEL_ORDER_AMQP_URL`. `tests/system/features/order-acceptance.feature` proves delivery through the running stack.

The tests call the router directly and start no listener, so they run while the container holds port 4001. Before the tests, `test/test_helper.exs` runs every pending migration on the database, and the run stops with the reason if the database does not answer. Each test that reaches the database runs in an Ecto SQL sandbox transaction, which rolls back, so a test leaves no rows behind. The tests build each `purchase.submitted` from the example in `contracts/events.md`, and validate each `order.accepted` they publish against its data schema there.
