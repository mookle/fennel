# Task: Decrement stock on `order.accepted`, once for each Order

Replace the logging stub in `product`'s `order.accepted` consumer with the real one. For each new `order_id`, `product` lowers the stock of each line's SKU by the line's quantity, and records the `order_id` in `processed_events` in the same transaction. A repeat of an `order_id` changes nothing. This covers item 26 of `roadmap.md`, and with it the demo flow runs end to end: the last pending scenario, `@017-outcome-4`, passes.

"A message" means a message that `product` consumes from `product.order.accepted`. "Valid" means the message passes every check under "Valid messages" in Facts. "A new `order_id`" means one that is not in `processed_events` when its message arrives, and "a repeat" means one that is. "The stored stock" means `sku_stock.available_quantity`. "Stored" means committed to `product`'s database. "`batchGet`" means `GET /v1/skus:batchGet`.

## Outcome

The decrement:

1. A valid message with a new `order_id` lowers the stored stock of each line's SKU by the line's `quantity`, and sets that row's `updated_at` to the time of the write.
2. A message whose `lines` name one `sku_id` more than once is not valid. `product` handles it as Outcome 11 says, and no stock changes.
3. The decrement is unconditional. The stored stock can fall below zero, and nothing refuses or caps it (ADR-0005).
4. When a line's SKU exists but has no `sku_stock` row, `product` creates the row with an `available_quantity` of minus the line's `quantity`, and with `created_at` equal to `updated_at`. The oversell is recorded as any other.
5. When a line's SKU does not exist, `product` writes nothing for that line, and logs it once at warning level with the `order_id`, the `sku_id` and the `quantity`. The message's other lines are decremented as Outcome 1 says, its `order_id` is stored as Outcome 6 says, and the message is acked.

Once for each Order:

6. A new `order_id` is stored in `processed_events` exactly once, in the same transaction as the message's decrements.
7. A repeat changes no stored stock and stores nothing, whatever its `lines` hold. `product` logs it once at info level as already handled, with its `order_id`, and acks it.
8. Handling is all or nothing. If any write of a message fails, no stored stock changes, no `processed_events` row is stored for it, and `product` logs the failure at warning level and returns the message to the queue with a requeue. A message that keeps failing reaches the delivery limit and is dead-lettered (`contracts/events.md`).
9. `product` acks a message only after its transaction commits.

The read:

10. `batchGet` reports an SKU's `available_quantity` as its stored stock when that is zero or more, and as 0 when it is below zero. An SKU with no `sku_stock` row still reports 0.

Invalid messages and shutdown:

11. A message that is not valid stores nothing and changes no stock. `product` logs it once at warning level with the reason, and rejects it without requeue, so the broker dead-letters it to `product.order.accepted.dead-letter`, as it does today.
12. On SIGTERM, `product` finishes the message in hand, its transaction and its ack or requeue included, and still exits 0 within 8 seconds of the signal (task 011).

The checks:

13. `scripts/check.sh` exits 0. The demo feature's scenario `@017-outcome-4` passes without its `@pending` tag, and no scenario in `tests/system/features` carries `@pending`.

## Judged criteria

- The decrement and the dedupe live in one package that owns stock, such as `internal/inventory` (`docs/services/product.md`, "Domain footprint"). The consumer parses, validates, calls it, and acks, rejects or requeues. The catalogue store does not write stock.
- Nothing of the logging stub remains in `apps/product`: no comment, doc comment or README text that says `product` only logs `order.accepted`, does not yet decrement or does not yet dedupe.
- `docs/services/product.md`, `apps/product/README.md` and the `product` consumer behaviour in `contracts/events.md` agree with the code. Each says that the stored stock can go below zero while `batchGet` reports 0, and what happens to a line whose SKU does not exist or has no stock row.

## Out of scope

- Any change to `apps/cart`, `apps/order`, `contracts/product.openapi.yaml`, `rabbitmq/`, `compose.yaml`, `scripts/` or `.claude/`. In `contracts/events.md`, only the prose of "Consumer behaviour (`product`)" changes.
- A reservation or a hold on stock (ADR-0005), and any endpoint that reads or writes stock other than `batchGet`'s read.
- Restoring stock in a test through SQL or any write path. There is none.
- Checking an Order's `shop_id` against the shop of its SKUs, or reading `accepted_at`.
- Pausing an Order for the buyer's consent, or telling `order` about a missing SKU. The roadmap gains a line for it (Facts, Documentation).
- Consuming more than one message at a time.

## Facts

### Decisions made while planning (user)

- The stored stock keeps its real balance below zero, so the oversell stays on record. `batchGet` reports `max(0, available_quantity)`, because `ResolvedSku.available_quantity` has `minimum: 0` in `contracts/product.openapi.yaml`. The contract does not change (Outcome 3 and 10).
- A line whose SKU was deleted between checkout and acceptance is skipped with a warning, and the rest of the Order is decremented. Dead-lettering the whole message would leave its other lines never decremented, and a replay could not help, because the SKU is gone for good (Outcome 5).
- An SKU that exists but has no `sku_stock` row gets one, at minus the quantity, recorded as an oversell (Outcome 4).
- Roadmap: add a line to investigate more Order states, such as pausing an Order to get the buyer's consent before the shop commits, for example when a missing SKU makes the Purchase pointless.

### Decisions made while planning (planner)

- A repeat is detected by inserting the `order_id` into `processed_events` first in the transaction. A conflict on its primary key means a repeat, and the transaction stores nothing else. This follows task 021's dedupe in `order`.
- The decrement of an SKU that has a row and the creation of a row that is missing are one upsert: insert at minus the quantity, or on conflict lower the existing value. The statement sets `updated_at` to the time of the write (ADR-0025), and an insert sets `created_at` and `updated_at` from one timestamp (ADR-0018).
- A line whose SKU does not exist is found by reading `skus` in the transaction. If the SKU is deleted between that read and the write, the foreign key fails the transaction, the message is requeued (Outcome 8), and the redelivery skips the line.
- The transaction writes the SKUs in `sku_id` order, so two transactions never wait on each other's rows in opposite orders.
- The message in hand is handled under its own timeout of 5 seconds, not the shutdown signal's context, so SIGTERM does not cancel a transaction midway. The 5 seconds fit inside the 8-second `shutdownTimeout` (`apps/product/cmd/product/main.go`). A transaction that times out counts as a failed write (Outcome 8).
- The info line for each valid message stays as it is, with `event_id`, `event_type`, `order_id` and `purchase_id` (task 011, user ruling there). The resilience scenarios find messages by it. A repeat logs that line and then the line of Outcome 7.
- No ADR. The read clamp and the skip follow from ADR-0005 and the contract, and `docs/services/product.md` records them.

### Valid messages

A message is valid when all of these hold:

- It is a JSON envelope with `type` `order.accepted` and an object `data`, as today (`apps/product/internal/consumer/handle.go`).
- `data.order_id` is a lowercase UUID string (ADR-0024).
- `data.purchase_id` is a string, as today. `product` logs it and reads nothing else from it.
- `data.lines` is an array with at least one entry. Each entry has a `sku_id` that is a lowercase UUID string, and a `quantity` that is an integer from 1 to 2147483647, the range of the `integer` column.
- No `sku_id` appears more than once in `data.lines` (user, planning). An Order holds one OrderSku per SKU (task 021), so a repeat means a malformed message.
- `shop_id` and `accepted_at` are not checked, because `product` does not read them. Unknown keys are ignored.

The reason in Outcome 11's log line names the first check that fails.

### Schema

- One goose migration, `apps/product/migrations/00003_processed_events.sql`: `processed_events` with `order_id uuid PRIMARY KEY` and `processed_at timestamptz NOT NULL DEFAULT now()`. It is a bookkeeping table, so it keeps its natural key (ADR-0024), and it is insert-only, so it has no `updated_at`. A comment says so, in the style of `00002_skus.sql`.
- `sku_stock` keeps its shape. It already allows a value below zero, and its comment already says why (`00002_skus.sql`).
- The read clamp goes in `skusQuery` (`apps/product/internal/catalogue/store.go`), which today reads `COALESCE(st.available_quantity, 0)`.

### Tests

- The Go tests that need Postgres follow the protocol in `apps/product/README.md`, "Testing": a schema of their own, a fixture in `testdata/`, and no test that changes what another reads.
- Build each `order.accepted` body in the new unit tests from the example in `contracts/events.md`, and change only the values a test needs, as `cart` and `order` build theirs.
- Outcome 2, 3, 4, 6, 8, 9, 10, 11 and 12 are proved by unit tests, and Outcome 11's new checks too. Outcome 4 and 10 need a stock row the seed lacks or a value below zero, and driving a seed SKU below zero would starve every later scenario of the run.
- These Outcome lines each get a system test scenario (rule 1 of `tests/system/README.md`):
  - 1: publish an `order.accepted` for both seed SKUs, and see each SKU's `available_quantity` through `batchGet` fall by its quantity.
  - 7: publish one `order.accepted` twice, then a second `order.accepted` as a control. Once the control's decrement shows, the first must have fallen exactly once. `product` handles one message at a time, in the order of its queue.
  - 5: publish an `order.accepted` with a line for the `missing` id of the `SkuBatch` example in `contracts/product.openapi.yaml`, which the seed lacks, and a line for a seed SKU. The seed SKU falls, and the message does not reach the dead-letter queue.
  - 11: add rows to the `product` examples of the dead-letter outline in `unhandled-messages.feature`, at least an `order.accepted` with no `lines`, one whose line has a `quantity` of 0, and one whose `lines` name one `sku_id` twice.
- Each new message comes from `support/messages.py`, so it carries ids of its own (rule 10).
- Every scenario measures the change in stock from a value it reads first, and keeps its quantities small. No scenario restores the stock it lowers, because nothing can raise stock, and each run starts on a fresh stack with 1000 of each seed SKU (ADR-0037). This is the recorded decision that rule 12 of `tests/system/README.md` asks for.
- `@017-outcome-4` loses `@pending` (rule 17). Follow rule 16 for every tag the change affects.

### Documentation

- `apps/product/README.md`: rewrite "Consuming `order.accepted`" for the decrement, the dedupe, the skip and the requeue. For what makes a message valid, it points to "Consumer behaviour (`product`)" in `contracts/events.md` and does not list the checks itself (user, I-003).
- `docs/services/product.md`: "Event consumption" says what Outcome 3 to 5 and 10 say. The paragraph on `batchGet` says that it reports 0 for an SKU whose stock is below zero.
- `contracts/events.md`: "Consumer behaviour (`product`)" describes the dedupe inside the transaction, the skip of a missing SKU, the row created for an SKU with no stock row, and the ack after the commit.
- `contracts/events.md` is the engineer's to edit, because the technical-writer's write scope does not include `contracts/` (user, L-021). The technical-writer leaves any issue in that file to the engineer.
- Step 1 of "Consumer behaviour (`product`)" lists every check under "Valid messages" above, in the order `product` makes them, and says that `product` checks nothing else. The contract stands on its own: it points to no other document for the checks (user, I-003).
- `roadmap.md`: add one line to the end of "After the deadline", numbered after the last: investigate more Order states, such as a paused Order that waits for the buyer's consent before the shop commits, for example when an SKU of the Purchase no longer exists. Note that `order` never reads `product` (ADR-0004), so a pause needs a way for `order` to learn that an SKU is gone.
- Prose follows `docs/AUTHORING.md`.

## Revisions

### r001
Refs: L-021
- Facts, Documentation: the engineer edits `contracts/events.md`, and the technical-writer leaves any issue in that file, I-003 included, to the engineer.

### r002
Refs: I-003
- Facts, Documentation: step 1 of the `product` consumer behaviour in `contracts/events.md` lists every check `product` makes, in the order it makes them, in place of the pointer to `apps/product/README.md` and the claim that `product` adds one check to the schema.
- Facts, Documentation: `apps/product/README.md`, "Consuming `order.accepted`", drops its list of checks and points to the contract for them.
