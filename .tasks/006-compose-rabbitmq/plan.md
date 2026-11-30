# Task: RabbitMQ in Compose

Roadmap item 3. Add RabbitMQ to `compose.yaml` as one service, `rabbitmq`. The broker loads its topology from a definitions file at start: one durable topic exchange, one durable quorum queue per consumer of each event in `contracts/events.md`, and one user per service. No service connects to it yet. Item 9 makes `cart` publish, and item 11 makes `order` consume.

"The management API" means the RabbitMQ management HTTP API at `http://127.0.0.1:15672/api`, called as the operator user `dev`. "The vhost" means the default vhost, `/`.

## Outcome
1. `docker compose up -d --wait rabbitmq` exits 0, and `rabbitmq` reports healthy.
2. `GET /api/overview` on the management API returns 200.
3. In `docker compose config`, the only published port of `rabbitmq` is container port 15672, bound to host IP `127.0.0.1` on host port 15672. Nothing publishes 5672.
4. The vhost holds an exchange `fennel.events` of type `topic`, with `durable` true and `auto_delete` false.
5. The vhost holds a queue `order.purchase.submitted` with `durable` true and the argument `x-queue-type` equal to `quorum`.
6. The vhost holds a queue `product.order.accepted` with `durable` true and the argument `x-queue-type` equal to `quorum`.
7. A message published to `fennel.events` with routing key `purchase.submitted` arrives in the queue `order.purchase.submitted`, and not in `product.order.accepted`.
8. A message published to `fennel.events` with routing key `order.accepted` arrives in the queue `product.order.accepted`, and not in `order.purchase.submitted`.
9. The broker's users are exactly `cart`, `order`, `product` and `dev`. There is no `guest` user.
10. Each of `cart`, `order` and `product` authenticates with its password (`rabbitmqctl authenticate_user` in the container succeeds).
11. Each of `cart`, `order` and `product` has configure, write and read permission `.*` on the vhost, and no tags.
12. `dev` has the `administrator` tag, and authenticates with its password.
13. After the acceptance test, neither queue holds a message that the test published.

## Judged criteria
- The header comment of `compose.yaml` no longer says that RabbitMQ is yet to join, and the `rabbitmq` service's comments say why only the management UI is published, that each service has its own user, and that the full permissions are provisional (see Facts).
- `contracts/events.md` names the exchange `fennel.events` and its type, and says that each consumer of an event has its own durable quorum queue, named `<consumer>.<event>` and bound to that exchange with the event's routing key. Nothing else in the file changes meaning.
- The `RabbitMQ` bullet under Deployment in `docs/ARCHITECTURE.md` is still accurate, or is edited so it is.
- The definitions file holds the whole topology, so no outcome depends on a step run by hand or by a script after start.

## Out of scope
- Any client code, dependency or config in `cart`, `order` or `product`, and any change under `apps/`.
- A `depends_on` from any service to `rabbitmq`, or any environment variable that gives a service its broker credentials (item 9 onward).
- Narrowing the per-service permissions below `.*`.
- A dead-letter exchange, message TTLs, queue length limits, policies, or a second vhost.
- TLS, or publishing port 5672 on the host.
- Creating the `apps/order` project (item 10).
- Running `docker compose down`, removing volumes, stopping or restarting any Compose service, or purging a queue in the acceptance test.

## Facts
- The topology is declared in a definitions file that RabbitMQ loads at start through `load_definitions` in its config, not by any service (user, planning). Reason: the broker owns the topology, so it exists before any service connects, one file shows all of it, and no service carries declaration code. If the services declared it, they would depend on starting in a set order. Rejected: each service declaring what it uses when it connects (producer the exchange, consumer its queue and binding); a script run after the broker starts (user, revision r001).
- One durable topic exchange, `fennel.events`, routes both events by routing key (user, planning; routing keys from `contracts/events.md`). Reason: routing by event name lets a later binding match on a pattern without changing the exchange. Rejected: a direct exchange, which routes exact keys but cannot match a pattern; a fanout exchange per event, which means more exchanges (user, revision r001).
- Each queue belongs to one consumer of one event and is named `<consumer>.<event>`: `order.purchase.submitted` and `product.order.accepted`, after the consumers in `contracts/events.md` (user, revision r001). Each is a durable quorum queue (roadmap item 3; ADR-0006). Reason: a published event is not scoped to its consumer, since more may want it later (`contracts/events.md` expects several per event in a fuller build). The routing key keeps the message free of its consumer. Consumers that share one RabbitMQ queue take turns, each message going to only one of them, so each consuming service needs its own queue bound to the event's routing key. Rejected: a queue named after the event alone, which serves only one consuming service per event (user, revision r001).
- One user per service: `cart`, `order` and `product`, mirroring one token per caller (ADR-0033; user, planning). `order` gets its user now, although its project arrives with item 10.
- Each service user has full permissions (`.*` for configure, write and read) on the vhost. This is provisional: the user wants it evaluated later, and the `compose.yaml` comment must say so (user, planning).
- `dev` is the operator user, for the management UI and the acceptance test, as `FENNEL_PRODUCT_TOKEN_DEV` is for calling `product` by hand (planning).
- Only the management UI is published, on `127.0.0.1:15672`. Services reach AMQP on the Compose network at `rabbitmq:5672` (user, planning).
- Every password is for local use only, as the tokens in `compose.yaml` are. The plaintext of each sits in a comment beside the `rabbitmq` service in `compose.yaml`, so item 9 and the acceptance test can find it. The definitions file may hold a hash made with `rabbitmqctl hash_password` in place of the plaintext.
- Use the official image at `rabbitmq:4-management`. Quorum queues and the management API need nothing beyond it (planning).
- Put the definitions file and the broker config under `rabbitmq/` at the repository root, mounted read-only (planning).
- Give `rabbitmq` a fixed `hostname` and a named volume for its data, as `product-db` has, so the node name and any durable messages survive a recreated container (planning; `compose.yaml`).
- When the definitions file declares users, RabbitMQ does not create `guest`, which line 9 relies on.
- The management API can publish to an exchange (`POST /api/exchanges/%2F/fennel.events/publish`) and take messages from a queue (`POST /api/queues/%2F/<queue>/get` with `ackmode` `ack_requeue_false`), so the acceptance test needs only `curl` and `docker compose exec`.
- Nothing consumes either queue yet. The acceptance test may fail at setup when a queue is not empty, rather than purge it, and it removes every message it publishes (line 13).
- The acceptance test is `tests/acceptance/006-compose-rabbitmq.test.sh`. It follows `tests/acceptance/README.md` and, like `tests/acceptance/004-cart-product-token.test.sh`, brings up what it needs with `docker compose up` and never takes the stack down.
- `scripts/check.sh` already runs `docker compose config --quiet` and the acceptance tests, so it needs no change.

## Revisions

### r001
Refs: L-005, I-001
- Queues are named `<consumer>.<event>`, not after the event alone: Outcomes 5 to 8, the opening paragraph, the `contracts/events.md` judged criterion and the queue Fact now name `order.purchase.submitted` and `product.order.accepted`.
- Facts give the reason and the rejected alternatives for the definitions file, the topic exchange and the queue naming, for ADR-0034 to record.

### r002
Refs: L-014
- ADR-0035 has been deleted, and its contents rolled into ADR-0034.
