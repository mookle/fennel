# order (Elixir) - Design

## Purpose

`order` owns the Order domain. It consumes `purchase.submitted`, splits it into one `Order` per shop, and runs the order state machine as far as acceptance. `order` owns **obligation** (ADR-0013).

The build ends when a shop accepts an order (ADR-0016). Invoicing, payment, dispatch and completion are future work. They reattach at `order.accepted`.

`user_id` and `shop_id` are opaque identifiers that out-of-scope domains own.

## Shape

`order` is a standalone Elixir project and deployable (ADR-0014). It shares no code and no database with `cart`, and only `purchase.submitted` over RabbitMQ crosses between them. This project defines its own event envelope and payload struct, and `contracts/events.md` is the shared truth.

`order` **never reads `product`**. Everything it needs arrives crystallised in the event (ADR-0004). Its only contact with `product` is the `order.accepted` event it emits.

## Order creation

Consuming `purchase.submitted` is the only path that creates an Order. There is no create endpoint, and nothing else writes the `orders` table.

On consume, check that the message is valid (`apps/order/README.md` lists the checks). A message that is not valid is rejected without requeue, so the broker dead-letters it.

In one transaction covering the whole message, insert `purchase_id` into `processed_events`, then split the lines by `shop_id` into one Order per shop. For each shop grouping: generate an `order_id` and create the `Order`, adding its related `purchase_id`, a `placed` status in `OrderStatusHistory`, its `OrderSku` snapshots and its address. The dedupe row commits with the orders, so a redelivery after a crash either finds the row or finds no orders, never half of each. A conflict on the `purchase_id` key means the Purchase is a **redelivery**: the transaction stores nothing, whatever the new message holds.

After the creation commits, the acceptance policy runs on each Order of the Purchase that is still `placed`, each in a transaction of its own. A redelivery therefore accepts any Order that a crash left `placed`. Then `order` publishes one `order.accepted` for each Order of the Purchase that is `accepted`, and acks once the broker confirms every publish. A failed publish returns the message to the queue with a requeue, and the rows already stored stay.

A failed read or write makes `order` check the database. When the database answers, the message is requeued at once. When it does not, `order` holds the message and takes no other until the database is back, then requeues it, so that an outage does not spend the deliveries after which the broker dead-letters a valid Purchase. SIGTERM ends the wait. `contracts/events.md` gives the procedure, and `apps/order/README.md` the logs and the limits.

A redelivery publishes the `order.accepted` of its accepted Orders again, with the same `data`, and only the envelope `id` is new. If it stopped at the dedupe instead, an `order.accepted` whose publish failed after the commit would be lost for good, because the requeued message would meet the dedupe. `product` dedupes on `order_id`, so the second publish is safe.

The rule "one Purchase becomes one Order per shop" is an Order policy and lives only here. `cart` knows nothing about it (ADR-0011).

## Identity (ADR-0011)

- **`purchase_id`**: `cart` mints it, and it arrives on the event. `order` carries it as an opaque back-reference and never mints one.
- **`order_id`**: `order` mints it when it creates the Order. It never crosses back to `cart`.

Only `purchase_id` crosses the boundary. Neither service names the other's resources.

## Model

The model keeps two entities, **item and group**, with the group (the Order) as the first-class citizen. The group is per shop, because it ties the process to one shop and one user.

- `Order` (the group): `id` (`order_id`), `purchase_id` (a back-reference), `user_id`, `shop_id`, `delivery_address` (a snapshot, held as one `jsonb` column), `created_at`. It carries no status column.
- `OrderSku` (the item): an immutable crystallised snapshot. **Nobody can edit it, and it has no status** (ADR-0004). Fields: `order_id`, `sku_id` (the source reference), `sku_code`, `name`, `description`, `unit_price`, `currency`, `quantity`, `line_shipping_cost`.
- `OrderStatusHistory`: `order_id`, `status`, `reason`, `created_at`. The history goes in a separate table because these transitions are facts: acceptance and rejection are seller decisions, and each one carries a `reason` that a marketplace must be able to produce later (ADR-0019). An Order's current status is the latest row here, the one with the latest `created_at`. `order` exposes no read that filters orders by status, so caching status directly on `Order` gains little.
- `processed_events`: `purchase_id` (primary key), `processed_at`. The consumer's dedupe ledger, and infrastructure rather than domain: the primary key is what makes at-least-once delivery unable to create the same orders twice (ADR-0006). Each consuming service keeps its own, and `product` has an equivalent keyed on `order_id`.

`orders`, `order_skus` and `order_status_history` are insert-only. A status change is a new history row, and an OrderSku is immutable, so these tables carry `created_at` and no `updated_at`.

## Order state machine

The machine is an explicit transition module, `Order.Transition`. It allows only `placed` to `accepted`, `rejected` or `cancelled`, refuses any other change and stores nothing for it. It is the only code that writes `OrderStatusHistory`. Each change locks the Order's row, reads its latest status and inserts the new row in one transaction.

**In this build:** `placed` to `accepted`, with `rejected` and `cancelled` as terminal branches from `placed`.

| From | Event | To | Notes |
|---|---|---|---|
| (none) | consume `purchase.submitted` | `placed` | one order per shop group. One transaction creates the order and its SKUs |
| `placed` | accept | `accepted` | the shop commits to fulfil the order. Emits `order.accepted` |
| `placed` | reject | `rejected` | the shop refuses the order. Terminal |
| `placed` | cancel | `cancelled` | the buyer cancels before acceptance. Terminal |

**Placed is a buyer fact. Accepted is a seller fact** (ADR-0005). Placement means the buyer submitted. Acceptance means the shop committed, and in a marketplace the shop is a third party that can decline. The two states stay distinct, which lets the stock decrement mean "on commitment" and not "on submission".

### Acceptance policy

The transition is automatic for now. It lives behind one **acceptance policy** seam, `Order.Acceptance.policy/1`, an auto-accept rule that always accepts, and a test replaces it through the `:policy` option of `Order.Consumer`. A policy returns `:accept` or `{:reject, reason}`, and a rejection stores a `rejected` row carrying the reason. The seam replaces inline code at the call site, so a real seller-driven or rules-driven acceptance replaces one function.

`rejected` is implemented and reachable, even though nothing triggers it yet. A state machine with one path is a queue. The branch is what makes acceptance a decision.

### Deferred

`dispatched`, `completed`, `returned` and `merged` are out of scope for this build (ADR-0016). So are returns and exchanges, changes to order items after placement, and order merging. They extend the machine past `accepted`, and they change nothing below it.

Two more statuses are named here so a fuller build reuses the words, and both stay deferred:

- `superseded`: closes an Order that a corrected reissue replaces (an address change, a discount). It is the mechanism behind change-after-placement, and it needs a link from the closed Order to its replacement, which is the one model change on this list.
- `reversed`: the post-`accepted` counterpart of `cancelled`. It stays a separate status because cancelling before commitment undoes nothing, while reversing after it must undo the stock decrement and, in a fuller build, the payment. One `reversed` state covers withdrawal by the buyer, the seller or both: the actor belongs on the history row, so a `void` or `closed` variant would encode in the status value what an `actor` column on `OrderStatusHistory` records better (ADR-0019).

## Events

**Consumed:** `purchase.submitted`, from `cart`. The consumer dedupes on `purchase_id`, and a redelivery stores nothing new but publishes again (see Order creation).

**Emitted:** `order.accepted`, one message per accepted order, built from the stored rows, and published again for a redelivered Purchase. It is consumed by `product` for the stock decrement (ADR-0005). Delivery is at-least-once, and `product` dedupes on `order_id`.

`placed` is a state, not an event. Nothing consumes one, so `order` emits none (ADR-0005). A fuller build emits more lifecycle events, each with several consumers.

## Persistence

`order` owns its own Postgres database (ADR-0002): `orders`, `order_skus`, `order_status_history` and `processed_events`. No service queries another's database.

## Out of scope

Invoicing, payment, transactions and settlement (ADR-0016). Dispatch and delivery tracking, returns and exchanges, order merging, and stock reservation. The item and group model stays general on purpose, so invoices and subscriptions can attach at `order.accepted` later.
