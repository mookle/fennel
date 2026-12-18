# cart

## Purpose

`cart` owns the Cart domain: cart management, the checkout procedure, and the durable `Purchase` that checkout submits. It is the buyer's side of the system. It is also the only synchronous consumer of the `product` service (ADR-0002).

`cart` owns a buyer's **intent**. It never creates an order, never mints an `order_id`, and never touches money (ADR-0013).

`user_id` and `shop_id` are opaque identifiers that out-of-scope domains own.

## Shape

`cart` is a standalone Elixir project and deployable (ADR-0014). It shares no code and no database with `order`, and only `purchase.submitted` over RabbitMQ crosses between them. This project defines its own event envelope and payload struct with `contracts/events.md` as the shared truth.

`apps/cart/README.md` covers running the service and the tests.

## Domain model

A cart organises items (potentially from multiple shops), the payment method and the delivery address. The prices it shows are advisory, because `cart` fetches them live from `product`. A price becomes a fact only when the Purchase crystallises it at submission, so a cart holds nothing worth a price lock.

- `Cart`: `user_id`, `delivery_address` (embedded), `payment_method_ref` (an opaque token), `created_at`, `updated_at`. A user has one Cart, keyed by `user_id`, and a Cart has no id (ADR-0038). There is no status column. Existence is the status: submission deletes the cart, and abandonment derives from age (ADR-0022).
- `CartItem`: `sku_id`, `shop_id` and `quantity`. The add stores the `shop_id` that `product` gives for the SKU, and each later add of the same SKU replaces it. The rest is a reference only: `cart` fetches the descriptive and price data from `product` for display and at checkout, and checkout takes the `shop_id` for the Purchase from its own fresh call.
- `Purchase`: the durable record of what the buyer submitted. `cart` creates it at the gate, and it is immutable after that. Fields: `id` (`purchase_id`), `user_id`, `delivery_address` (a snapshot), `lines` (the submitted snapshot: `sku_id`, `shop_id`, `sku_code`, `name`, `description`, `unit_price`, `currency`, `quantity`), `shipping` (per line and total), `submitted_at`.

The model puts `payment_method_ref` on the cart, because selection is intent. Nothing consumes it while payment is out of scope, so it does not cross the boundary on the event (ADR-0001).

### Purchase is the buyer-facing anchor

The "my order" read view reads the `Purchase` in this service's own database. That is deliberate. The buyer's view never reaches into the database of `order`, so the storage isolation rule holds without a cross-service read path (ADR-0002).

Purchase is also where intent becomes a record. Unlike the cart that produced it, a Purchase is durable and immutable. It is the only durable thing this service owns that outlives a session.

## Memory-first lifecycle (ADR-0012)

- One process holds each active cart (`Registry` plus `DynamicSupervisor`), registered under its `user_id`. The user's first successful add creates it (ADR-0038). The state lives in the process. Snapshots and the idle timeout do not exist yet, so a cart lives until a restart or until its process exits. The service does not restart a process that exits abnormally, and the user's next add creates a new cart.
- Snapshots flush to Postgres on **idle timeout** (about 15 minutes) and on **graceful drain**. The drain traps SIGTERM, so a container restart does not lose carts. Submission deletes the row instead of flushing it (ADR-0022).
- If a process misses on access, it rehydrates from the last snapshot. A miss with no snapshot mints a fresh cart, which is also the path after submission.
- A cart is **abandoned** when its `updated_at` is older than 48 hours (configurable). Nothing stores that status. It is derived wherever it is read, and a new write revives the cart because the write resets the age (ADR-0021, ADR-0022). Abandoned rows linger until an out-of-band process removes them, which this build defers.
- A crash between flushes loses the recent edits. This build accepts that.
- The cart table in the database is a snapshot store, not a source of truth. Nothing downstream may depend on how fresh it is.

## Checkout procedure

Checkout is a stateless procedure, not a store. It is the move from intent to obligation, and it **ends at submission**. It does not split the cart into per-shop orders, and it mints no `order_id`. It commits one Purchase and announces it.

1. Validate the cart. Call `GET /v1/skus:batchGet` on `product` to refresh the descriptive and price data, and to confirm that each SKU still exists.
2. Check the stock before submission. Confirm that `available_quantity >= quantity` for every line. This is a synchronous read with no hold. See the ADR-0005 scaling note on oversell.
3. Get a shipping quote. Call `POST /v1/shipping/quote`, and group the lines by shop for the call. The returned costs are opaque (ADR-0007), and checkout records them per line. This grouping is for the quote only, not for order creation.
4. Mint a `purchase_id`. In one transaction, persist the **Purchase** with the crystallised submitted lines, the address and the shipping costs, and delete the cart row (ADR-0022).
5. Publish one **`purchase.submitted`** event. One message carries the whole Purchase, and each line carries its `shop_id`. Gate the success response on the broker publisher confirm.
6. Stop the cart process.

This build runs steps 1, 2, 5 and 6, and generates the `purchase_id` of step 4. It defers three things, each to its roadmap item. Step 3, the shipping quote, is item 34, and until then the event's shipping is zero, in the lines' one currency. Step 4's persisting of the Purchase and deleting of the cart row is item 32, and until then a Purchase exists only as its event. The delivery address is item 39, and until then the event carries a fixed placeholder.

Steps 1 and 2 also refuse a cart whose SKUs carry more than one currency, because the zero shipping needs one. Checkout runs inside the cart's process, so the lines it reads are the lines it submits. `apps/cart/README.md` describes the replies and the timing.

The buyer gets "purchase submitted" and the `purchase_id`. The per-shop orders are created and accepted asynchronously.

Submission is producer-agnostic by design. A future bespoke or custom-order front end can publish `purchase.submitted` without a cart (ADR-0013).

## API surface

`contracts/cart.openapi.yaml` holds the contract for the buyer-facing API: add a CartItem at `/v1/users/{user_id}/cart/items`, which creates the user's Cart on its first success, and check out at `/v1/users/{user_id}/cart/checkout`.

## Product API dependency

`cart` is the only synchronous consumer of `product`. It uses the catalogue query, the SKU lookup and batch resolution, and the shipping quote. `contracts/product.openapi.yaml` holds the contract.

The test doubles for these calls come **from the examples in the contract**, not from hand-written payloads (ADR-0015). There is a `Product.Client` behaviour with Mox for the logic tests, plus a thin `Req.Test` layer that proves the real client parses real payloads.

Checkout depends on `product` being available. This build accepts that.

## Events

**Emitted:** `purchase.submitted`, one message per Purchase, consumed by `order`. See `contracts/events.md`.

**Consumed:** none. `cart` learns nothing about the orders its Purchase became. That asymmetry is intentional (ADR-0011). A real UI needs a read path or a push to show the order status.

## Persistence

`cart` owns its own Postgres database (ADR-0002). It holds the cart snapshots and the `purchases` table. No service queries another's database.

## Out of scope

Payment method capture beyond an opaque reference, vouchers, saved carts across devices, stock reservation or holds, price locks, and cart merging. User and Shop are opaque identifiers.
