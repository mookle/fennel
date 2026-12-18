# Task: Split each Purchase into one Order per shop, accept each, and publish its `order.accepted`

Replace the `order` facade with the real consumer. `order` validates each `purchase.submitted`, and in one transaction creates one Order per shop with its OrderSku snapshots, a `placed` row in its status history and the `purchase_id` in `processed_events`. It then runs the acceptance policy on each Order, and publishes one `order.accepted` per accepted Order, built from what it stored. A redelivered Purchase creates nothing new, and publishes the `order.accepted` of its accepted Orders again. This covers items 23, 24 and 25 of `roadmap.md`. Item 26, the stock decrement in `product`, is a task of its own.

"A message" means a message that `order` consumes from `order.purchase.submitted`. "Valid" means the message passes every check under "Valid messages" in Facts. "The Purchase" means the `data` of a valid message. "A new Purchase" means one whose `purchase_id` is not in `processed_events` when its message arrives, and "a redelivery" means one whose `purchase_id` is. "Stored" means committed to `order`'s database. "Published" means the broker confirmed the publish.

## Outcome

Creation:

1. A new Purchase whose `lines` hold N distinct `shop_id` values creates exactly N Orders, one for each `shop_id`. Each Order stores the Purchase's `purchase_id`, `user_id` and `delivery_address`, and an `id` that `order` mints, a lowercase UUIDv7.
2. Each Order stores one OrderSku for each line of its shop, and none for another shop's lines. The OrderSku takes `sku_id`, `sku_code`, `name`, `unit_price`, `currency` and `quantity` from the line, and its `description` from the line when the line has one, and is null otherwise. Its `line_shipping_cost` is the `cost` of the entry in `shipping.lines` with the same `sku_id`. Each stored amount equals the decimal its string carries.
3. Each new Order stores exactly one `placed` row in its status history, with a null reason, earlier than any other status row of that Order.
4. A new Purchase stores its `purchase_id` in `processed_events` exactly once.
5. Creation is all or nothing. If any write of a new Purchase fails, none of its Orders, OrderSkus, status rows or its `processed_events` row is stored, nothing is published for it, and the message returns to the queue with a requeue.

Acceptance:

6. The acceptance policy accepts every Order. Each Order that is `placed` after creation then stores one `accepted` row with a null reason, and `accepted` is its latest status.
7. For each Order whose latest status is `accepted`, `order` publishes exactly one `order.accepted` to `fennel.events`. Its `order_id` is the Order's `id`, and its `purchase_id` and `shop_id` are the Order's. Its `lines` hold one entry for each OrderSku of the Order, with that OrderSku's `sku_id` and `quantity`. Its `data.accepted_at` and the envelope's `occurred_at` both give the time stored on the Order's `accepted` row. The envelope `id` is a lowercase UUIDv7 minted for this publish. The event satisfies the `order.accepted` schema in `contracts/events.md`.
8. `order` acks the message only after the broker confirms every `order.accepted` of it. When any publish fails, the message returns to the queue with a requeue, as it does today (`apps/order/README.md`), and the stored Orders and status rows stay as they are.
9. When the policy rejects an Order, the Order stores one `rejected` row carrying the reason the policy gave, and no `accepted` row. `order` publishes no `order.accepted` for it, and handles the Purchase's other Orders as Outcome 6 to 8 say. When the policy rejects every Order of a Purchase, `order` publishes nothing and acks the message.
10. A status change is stored only for `placed` to `accepted`, `placed` to `rejected` and `placed` to `cancelled`. Any other change is refused, and stores nothing.

Redelivery:

11. A redelivery stores no Order, OrderSku, status row or `processed_events` row. This holds whether or not its `lines`, `user_id`, `delivery_address` or `shipping` match the first delivery's.
12. On a redelivery, each Order of that `purchase_id` that is still `placed` is accepted as Outcome 6 says.
13. On a redelivery, `order` publishes again one `order.accepted` for each Order of that `purchase_id` whose latest status is `accepted`, as Outcome 7 and 8 say. Each carries the same `data` and `occurred_at` as before. Only the envelope `id` is new.

Invalid messages:

14. A message that is not valid stores nothing and publishes nothing. `order` logs it once at warning level, with the reason and up to the first 200 bytes of its body, and rejects it without requeue, so the broker dead-letters it to `order.purchase.submitted.dead-letter`.

The checks:

15. `scripts/check.sh` exits 0. The demo feature's scenario `@017-outcome-3` passes without its `@pending` tag. `@017-outcome-4` still carries `@pending`.

## Judged criteria

- The acceptance policy is one function behind one seam, which the tests replace with a policy that rejects. One transition module holds the rules of Outcome 10, and it is the only code that writes the status history.
- Nothing of the facade remains in `apps/order`, in its code, its moduledocs or its README: no fixed `order_id`, envelope `id`, `shop_id` or lines, and no text that calls `order` a facade or says it ignores the Purchase.
- `contracts/events.md`, `docs/services/order.md` and `apps/order/README.md` agree with the code. Each says that a redelivery publishes the `order.accepted` of its accepted Orders again, and why.

## Out of scope

- Any change to `apps/product` or `apps/cart`. The dedupe and the stock decrement in `product` are item 26.
- Any change to the `data` schemas or the examples in `contracts/events.md`. Only the prose about delivery and `order`'s consumer behaviour changes.
- An outbox in `order`, or storing the envelope `id` of a published event.
- An HTTP read of Orders (item 35), and a system test that reads `order`'s database (item 37) (user, planning).
- Anything that triggers `cancelled`, a policy that ever rejects in the release, and any status past `accepted` (ADR-0016).
- Checking `shipping.total` against the costs, or a price against anything.
- More processors or a higher concurrency in `Order.Consumer`.
- Any change to `rabbitmq/`, `compose.yaml`, `scripts/` or `.claude/`.

## Facts

### Decisions made while planning (user)

- One task covers items 23, 24 and 25. Item 26 is a separate task in `product`.
- A redelivery publishes the `order.accepted` of its accepted Orders again, rather than ack and stop as `contracts/events.md` says today (Outcome 13). With "ack and stop", a commit followed by a failed publish loses the `order.accepted` for good: the requeued message meets the dedupe, and nothing publishes it. `product` dedupes on `order_id`, so a second publish is safe. The existing scenario `@016-outcome-9` relies on this: a publish the broker keeps refusing must reach the dead-letter queue at the delivery limit.
- The state machine follows `docs/services/order.md`: a transition module that allows only the changes of Outcome 10, and an acceptance policy that always accepts in the release. A rejection is reachable through the policy seam and proved by a unit test. Nothing triggers `cancelled`.
- `cancelled` is the buyer withdrawing before the shop commits, and `rejected` is the shop declining (`docs/services/order.md`). Neither has a trigger in this build.
- An invalid message is dead-lettered, and the checks are written in `order` with Ecto changesets. `jsv` stays a test-only dependency, so the release gains none.
- Unit tests prove the stored rows. The system tests prove the behaviour through `order.accepted`.

### Decisions made while planning (planner)

- Mint each UUIDv7 with the `uuidv7` package, as task 020 does in `cart` (user ruling there). Add it to `apps/order/mix.exs`.
- No ADR. The change to the dedupe is a change to one consumer's procedure, and `contracts/events.md` owns that procedure.
- `order` supplies every timestamp it stores in application code, so the `accepted_at` it publishes is exactly the time stored on the `accepted` row (Outcome 7 and 13). Each column also keeps `DEFAULT now()`, as `product`'s tables do.
- `orders`, `order_skus` and `order_status_history` are insert-only: a status change is a new history row, and an OrderSku is immutable (ADR-0004). So they carry `created_at` and no `updated_at`, as `docs/services/order.md` lists. ADR-0018 governs a column that exists, and requires none.
- The `lines` of an `order.accepted` follow no set order. The system test steps compare them as sorted lists. This is the recorded decision that rule 9 of `tests/system/README.md` asks for.
- `delivery_address` is stored on `orders` as one `jsonb` column, holding those of its seven keys (`contracts/events.md`) that the Purchase carries. It is a snapshot, and nothing queries inside it.
- Acceptance runs in its own transaction after the creation commits, one transaction per Order. The transition locks the Order's row, reads its latest status and inserts the new row in that transaction. A crash between creation and acceptance leaves Orders `placed`, and the redelivery accepts them (Outcome 12).
- A redelivery is detected by inserting into `processed_events` in the creation transaction. A conflict on its primary key means a redelivery, and the transaction stores nothing else.

### Schema

One Ecto migration in `apps/order/priv/repo/migrations`. The release runs it at start (`apps/order/README.md`).

- `orders`: `id uuid PRIMARY KEY DEFAULT uuidv7()`, `purchase_id uuid NOT NULL`, `user_id text NOT NULL`, `shop_id text NOT NULL`, `delivery_address jsonb NOT NULL`, `created_at timestamptz NOT NULL DEFAULT now()`. `UNIQUE (purchase_id, shop_id)` holds the rule of one Order per shop per Purchase.
- `order_skus`: `order_id uuid NOT NULL REFERENCES orders (id)`, `sku_id uuid NOT NULL`, `sku_code text NOT NULL`, `name text NOT NULL`, `description text`, `unit_price numeric(15,4) NOT NULL`, `currency text NOT NULL`, `quantity integer NOT NULL CHECK (quantity >= 1)`, `line_shipping_cost numeric(15,4) NOT NULL`, `created_at timestamptz NOT NULL DEFAULT now()`. `PRIMARY KEY (order_id, sku_id)`, a natural key (ADR-0024).
- `order_status_history`: `id uuid PRIMARY KEY DEFAULT uuidv7()`, `order_id uuid NOT NULL REFERENCES orders (id)`, `status text NOT NULL CHECK (status IN ('placed', 'accepted', 'rejected', 'cancelled'))`, `reason text`, `created_at timestamptz NOT NULL DEFAULT now()`, and an index on `order_id`.
- `processed_events`: `purchase_id uuid PRIMARY KEY`, `processed_at timestamptz NOT NULL DEFAULT now()`.
- Money is `NUMERIC(15,4)`, never a float (ADR-0017). Field names follow the naming rule in `docs/ARCHITECTURE.md`: `Order.id` is bare, and `OrderSku.order_id` and `OrderSku.sku_code` are qualified.
- Each table's migration says in a comment what the table holds and why its key is what it is, as `apps/product/migrations/00002_skus.sql` does.

### Valid messages

A message is valid when all of these hold:

- It is a JSON envelope with `type` `purchase.submitted` and an object `data`, as today (`Order.Consumer.purchase_submitted/1`).
- `data` satisfies the `purchase.submitted` data schema in `contracts/events.md`: every required field is present with its type, `lines` has at least one entry, and each `quantity` is an integer of at least 1. Unknown keys are ignored.
- `purchase_id` and each `sku_id`, in `lines` and in `shipping.lines`, is a lowercase UUID string. `user_id` and `shop_id` are any string (ADR-0024).
- `unit_price`, `shipping.total` and each shipping `cost` match `^\d{1,11}\.\d{4}$`: an unsigned decimal with exactly four places that fits `NUMERIC(15,4)` (ADR-0017).
- `currency` and `shipping.currency` match `^[A-Z]{3}$`, and each line's `currency` equals `shipping.currency`. An OrderSku stores one `currency`, and it covers both its `unit_price` and its `line_shipping_cost`.
- No `sku_id` appears twice in `lines`.
- `shipping.lines` holds exactly one entry for each `sku_id` in `lines`, and no other entry. Shipping sits at the top level of the event, and its `lines` key each cost by `sku_id` (`contracts/events.md`). Outcome 2 reads each OrderSku's `line_shipping_cost` from there. `cart` publishes exactly this shape (task 020, Outcome 4).

The reason in Outcome 14's log line names the first check that fails.

### Code

- `Order.Consumer` (`apps/order/lib/order/consumer.ex`) keeps its producer options, its one processor with `max_demand: 1`, its info log line per message, and its reject without requeue for an invalid message. Only `handle_message/3` and the checks change.
- `Order.Accepted` (`apps/order/lib/order/accepted.ex`) loses its fixed `@orders`, and builds each `order.accepted` from stored rows. It still publishes through `Order.Publisher.publish/4`, all the messages of one Purchase in one call, so the ack waits on one confirm.
- `Order.Publisher` stays as it is.
- An exception from the database fails the message, and `Order.Consumer`'s `on_failure: :reject_and_requeue` returns it to the queue (Outcome 5).

### Tests

- The unit tests reach `order-db` through the Ecto SQL sandbox, as `Order.RepoTest` does. The test run does not migrate (`config/config.exs`). `test/test_helper.exs` must run the migrations before the tests, or the tests must otherwise see the tables, and `scripts/check.sh` must still pass on a fresh `order-db`.
- Build every `purchase.submitted` in the unit tests from the example in `contracts/events.md`, and validate every `order.accepted` the tests publish against its data schema (`Order.EventContract`). Change a value of the example where a test needs to. Do not hand-write a payload.
- Outcome 2, 3, 4, 5, 6, 9, 10, 11 and 12 are proved by unit tests only, because they concern stored rows or need a stub policy or a failed write.
- These Outcome lines each get a system test scenario (rule 1 of `tests/system/README.md`):
  - 1 and 7 in `order-acceptance.feature`, through `order.accepted`.
  - 13: publish one `purchase.submitted` twice, and expect exactly two `order.accepted` for each shop, the two with the same `order_id`, `accepted_at` and lines.
  - 11: publish a `purchase.submitted`, then one with the same `purchase_id` and changed lines. Expect every `order.accepted` of both to carry the first's lines.
  - 14: add rows to the `order` examples of the dead-letter outline in `unhandled-messages.feature`, at least a `purchase.submitted` with no `lines` and one whose line lacks `shop_id`.
  - 8 keeps its existing scenario, `@016-outcome-9`.
- The step "each order.accepted carries that purchase_id, a lowercase UUIDv7 order_id of its own, and the SKU ids and quantities of its shop's lines" in `features/steps/order.py` compares lines as sorted lists (see the planner's decisions).
- Each new message a scenario publishes comes from `support/messages.py`, so it carries ids of its own (rule 10).
- Follow rule 16 for every tag the change affects, and rule 17 for `@017-outcome-3`.

### Documentation

- `contracts/events.md`: under "Delivery semantics", the idempotent consumers bullet says that `order` publishes the `order.accepted` of a repeated Purchase again rather than ignore it. Under "Consumer behaviour (`order`)", the steps describe the procedure of this task: check, dedupe within the creation transaction, accept, publish, ack after the confirm.
- `docs/services/order.md`: "Order creation" and "Events" describe the redelivery and when the ack comes. "Model" says that `delivery_address` is a `jsonb` snapshot and that the three entity tables are insert-only.
- `apps/order/README.md`: replace the facade's account at the top with what `order` does now, and what makes a message valid. Replace "The directory holds no migrations yet".
- Prose follows `docs/AUTHORING.md`.

## Revisions
