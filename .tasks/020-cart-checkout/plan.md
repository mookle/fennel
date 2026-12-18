# Task: Check out the user's cart, and submit what it holds

Replace the checkout facade in `cart` with a real checkout. Checkout resolves the cart's lines through `product`, checks the stock, mints a `purchase_id`, and publishes a `purchase.submitted` built from the cart. It answers 202 once the broker confirms, and the cart is then gone. This covers items 21 and 22 of `roadmap.md`, and builds on task 019, which gave each user one cart in a process of its own (ADR-0038).

"Checkout" means `POST /v1/users/{user_id}/cart/checkout`. "The resolve" means checkout's one call to `GET /v1/skus:batchGet` on `product` for the ids of every line in the cart. "The event" means the `purchase.submitted` a checkout publishes. "Nothing is published" means `cart` makes no publish to the broker.

## Outcome

Submission:

1. A checkout of a user's cart publishes exactly one event, and replies 202 with `{"purchase_id": ...}` only after the broker confirms it. The `purchase_id` is a lowercase UUIDv7 that `cart` mints for this checkout, and the event's `data.purchase_id` equals it.
2. The event's `lines` hold one line for each line of the cart. Each line takes its `sku_id` and `quantity` from the cart, and its `shop_id`, `sku_code`, `name`, `unit_price` (`price.amount`) and `currency` (`price.currency`) from the resolve. When the resolve gives a `description`, the line carries it, and otherwise the line has no `description` key.
3. The event's `user_id` is the `user_id` in the checkout's path. Its `delivery_address` is the fixed placeholder that today's facade publishes.
4. The event's `shipping` is zero: its `currency` is the lines' one currency, its `total` is `"0.0000"`, and its `lines` hold one entry for each `sku_id` of the cart, each with `cost` `"0.0000"`.
5. Each checkout's event has an envelope `id` of its own, a lowercase UUIDv7, and an `occurred_at` of the time of the checkout. The event satisfies the `purchase.submitted` schema in `contracts/events.md`.
6. After a 202, the user has no cart. A second checkout replies 404 with the error code `cart_not_found`, and publishes nothing. The user's next add creates a new cart, holding only the new line.

Refusals:

7. A checkout for a user who has no cart replies 404 with the error code `cart_not_found`, and publishes nothing.
8. When the resolve lacks any of the cart's SKUs, the checkout replies 422 with the error code `unknown_sku`, and `details` lists each missing `sku_id`.
9. When the resolved SKUs carry more than one currency, the checkout replies 422 with the error code `mixed_currency`.
10. When a line's quantity is more than its SKU's `available_quantity`, the checkout replies 409 with the error code `insufficient_stock`, and `details` lists the `sku_id` of each such line. A quantity equal to `available_quantity` passes.
11. When more than one of Outcome 19, 8, 9 and 10 applies, the checkout replies with the first that applies, in that order. So every 4xx reply rests on an answer that Outcome 19 found usable.
12. When the resolve fails, the checkout replies 502 with the error code `product_unavailable`.
13. When the broker does not confirm the event, the checkout replies 502 with the error code `broker_unavailable`, under the same conditions and within the same time limits as today's facade (`apps/cart/README.md`).
14. A checkout that replies anything other than 202 leaves the cart unchanged. Only Outcome 13 publishes anything. A later checkout of the same cart mints a new `purchase_id`.

Concurrency:

15. Of two or more checkouts of one cart made at the same time, exactly one replies 202 and publishes, and each of the others replies 404 with `cart_not_found`.
16. Each add that replies 201 while a checkout of the same user's cart is running ends up in exactly one place. If the cart takes it before the checkout, it is in that checkout's event. If not, it is in the user's next cart. An add made while a checkout is running waits for the checkout to end, and does not reply 500 or time out.

Time limits:

17. Each call from `cart` to `product`, the resolve and the add's call alike, ends within 10 seconds of its start, counting every attempt, retry and wait. A call that has no answer by then fails as Outcome 12 and the add's 502 `product_unavailable` already define.

The checks:

18. `scripts/check.sh` exits 0. The demo feature's scenario `@017-outcome-2` passes without its `@pending` tag. `@017-outcome-3` and `@017-outcome-4` still carry `@pending`.

Unusable answers from `product`:

19. When the resolve answers 200 but its answer is unusable, the checkout replies 502 with the error code `product_bad_response`, publishes nothing, and logs at warning level which rule the answer broke. The answer is unusable when any of these holds: its body has no `items` list; an element of `items` has no `sku_id` string; one `sku_id` appears more than once in `items`; or the entry for a cart SKU lacks a field that Outcome 2 or 10 needs, or holds one with the wrong type (L-007). An entry for an id that the cart does not hold is otherwise ignored.
20. When `product` answers the add's call with 200 but its answer is unusable, the add replies 502 with the error code `product_bad_response`, leaves the cart unchanged, and logs at warning level which rule the answer broke. The rules are those of Outcome 19, with `shop_id` as the one field the add needs. The add checks them before it checks for `unknown_sku`. When the call fails, the add still replies 502 `product_unavailable`.

## Judged criteria

- Checkout runs inside the cart's process, as one call, so the lines it reads are the lines it submits, and the process stops when it replies 202. The router holds no cart state.
- The resolve is one call to `product`, whatever the number of lines.
- Nothing of the checkout facade remains in `apps/cart`: no fixed `purchase_id`, no fixed envelope `id`, no fixed lines or shipping, and no text in code, moduledocs or the README that calls checkout a facade. The delivery address is the one fixed value left. The code and the README name it as a placeholder, and cite roadmap item 39.
- `contracts/cart.openapi.yaml` describes checkout as Outcome 1 to 16 and 19 define it, and the add's 502 replies as Outcome 20 and the add's `product_unavailable` define them. Every reply checkout can give, and the error code of each, appears with an example. The contract no longer calls checkout a facade, or says that it ignores the cart.
- `docs/services/cart.md` and `apps/cart/README.md` agree with the code. They say what checkout does now, and they name, with their roadmap items, the steps of the procedure this build still defers: the shipping quote (item 34), persisting the Purchase and deleting the cart row (item 32), and the delivery address (item 39).

## Out of scope

- Persisting the Purchase, Postgres, and the outbox (items 32 and 33). A Purchase exists only as its event.
- The shipping quote, `POST /v1/shipping/quote` (item 34).
- Setting the delivery address or the payment method (item 39), buyer auth, and `/v1/me/cart` (item 40).
- Reusing a `purchase_id` when a buyer retries after a 502, and retrying the publish (user, planning: item 33 solves both).
- Removing a line from the cart when checkout finds it unknown or short of stock. The buyer has no endpoint to remove a line yet.
- Any change to the add, other than what Outcome 6, 16, 17 and 20 require.
- Any change to `apps/product`, `apps/order`, `contracts/product.openapi.yaml`, `contracts/events.md`, `rabbitmq/`, `compose.yaml`, `scripts/` or `.claude/`.
- Reading `order.accepted` or any Order in `cart`. `cart` consumes no event (ADR-0011).

## Facts

### Decisions made while planning (user)

- The error codes and statuses: 404 `cart_not_found`, 422 `unknown_sku`, 422 `mixed_currency`, 409 `insufficient_stock`, 502 `product_unavailable`, 502 `product_bad_response`, 502 `broker_unavailable`. Every error body takes the contract's `Error` schema.
- An unusable answer from `product` is `product`'s fault, not the cart's, so it replies 502 `product_bad_response` and never a 4xx (Outcome 19 and 20). That includes an element of `items` with no `sku_id`, which a buyer could not act on. The checks of the answer come before the checks of the cart, so no 4xx rests on an answer that broke the contract (Outcome 11). `product_unavailable` means the call itself failed (Outcome 12).
- No cart can be empty, because the first add creates it and nothing removes a line (ADR-0038). So checkout has no `cart_empty` reply.
- The shipping currency is the lines' one currency, and a cart whose SKUs carry more than one is refused (Outcome 9). ADR-0017 forbids arithmetic across currencies, and ADR-0029 lets one shop hold products in two.
- A failed checkout keeps the cart, so the buyer can retry. A broker 502 does not prove that the event missed the queue, so a retry can create a second Purchase downstream under a new `purchase_id`. The build accepts this until the outbox (item 33).
- Checkout runs inside the cart process (Outcome 15 and 16). If checkout read the lines and published outside the process, two checkouts could each publish a Purchase, and an add could be lost between the read and the stop.
- The event's `user_id` comes from the path. Only the delivery address stays a placeholder, because setting it changes the API's request shape (item 39).
- Mint each UUIDv7 with the `uuidv7` package (https://github.com/martinthenth/uuidv7). Add it to `apps/cart/mix.exs`.
- Every descriptive field of an event line, `shop_id` included, comes from the resolve, so checkout copies each line from one read of `product` (ADR-0004, and the `ResolvedSku` description in `contracts/product.openapi.yaml`). The `shop_id` that the cart stores is for the client's view of the cart, which the add's reply carries (task 019, r001). Checkout does not read it.

### Process

- `Cart.UserCart` (`apps/cart/lib/cart/user_cart.ex`) holds each cart. Its process is `restart: :temporary` and registered under its `user_id` in `Cart.Registry`. A 202 stops it with a normal exit.
- The add already starts a new cart when the process it found has exited (`start_or_add/4`). That is how an add that waits behind a successful checkout lands in the next cart (Outcome 16). The add's call catches no `:timeout` today, and the default `GenServer.call` timeout is 5 seconds, so a checkout longer than that would fail a waiting add. Outcome 16 requires a fix.
- With Outcome 17, a checkout takes at most about 16 seconds: 10 for the resolve and 6 for the broker. The router's call into the process must not give up before the process does.
- Today `Cart.ProductClient` uses Req's defaults: up to four attempts, waits of 1, 2 and 4 seconds, a 15-second receive timeout and a 30-second connect timeout. So a `product` that accepts connections but never answers holds a call for about 67 seconds, and an unreachable network about 127 (user, planning: too long). Outcome 17 replaces them. The agent chooses the receive timeout, the connect timeout and the retries that fit inside 10 seconds, and records the choice.
- The 10-second limit holds in the release. A test may shorten it through config, as the tests already shorten the retry delay (`config/config.exs`), but a test also proves that the release's value is 10 seconds.
- `apps/cart/README.md`, "Calls to product", gives the retry timings of today's defaults. Rewrite it for the new limit.
- `Cart.ProductClient.batch_get/1` already resolves a list of ids, and logs each failed call.
- `Cart.Broker.publish/5` and its confirm gate stay as they are. `Cart.Checkout` builds the event from the cart in place of its fixed `data`.
- The cart holds at most 100 distinct SKUs (task 019), so the resolve fits the `batchGet` limit of 100 ids.

### Tests

- The unit tests stub `product` with `Req.Test`, and build every reply from the `SkuBatch` example in `contracts/product.openapi.yaml` (ADR-0015, `Cart.ProductContract`). Change a value of the example, such as an `available_quantity` or a currency, where a test needs to. Do not hand-write a payload.
- The unit tests validate each event's `data` against the schema in `contracts/events.md`, as the checkout tests do today (`Cart.EventContract`).
- These Outcome lines each get a system test scenario (rule 1 of `tests/system/README.md`): 1, 2, 3, 4, 6, 7 and 10. For Outcome 10, add more of shop A's SKU than the `available_quantity` that `product` reports for it. The seed holds 1000.
- Outcome 8, 9, 11, 12, 14, 15, 16, 19 and 20 are proved by unit tests only. The seed holds two SKUs in one currency and offers no way to delete one, and Outcome 15 and 16 concern the process model. Outcome 13 keeps its existing scenarios.
- Every scenario that checks out must first add to the user's cart: `checkout.feature`, `order-acceptance.feature`, `resilience.feature` and `demo-flow.feature`, through `features/steps/cart.py` and `support/services.py`.
- `order` still publishes fixed `order.accepted` lines: 1 of the `shop_42` SKU and 2 of the `shop_7` SKU (`apps/order/lib/order/accepted.ex`). So the cart in `order-acceptance.feature` must hold exactly those lines until items 24 and 25 land.
- The scenario tagged `@019-outcome-13` tests the facade, and goes. `@016-outcome-5` checks the lines against the `SkuBatch` example and the shipping against the `ShippingQuote` example, and is rewritten to check Outcome 2 and 4. Follow rule 16 for every tag the change affects.
- Replace the unit tests that pin earlier rules for an unusable answer with tests of Outcome 19 and 20: `product_unavailable` for a malformed entry, in the add and in the checkout (L-005, L-007), "the first entry counts", "an element with no `sku_id` is ignored" and "an answer with no `items` list resolves no SKU" (L-006). Build each unusable answer from the `SkuBatch` example by removing, duplicating or changing an entry. Any system scenario that checks such a reply follows.
- `@017-outcome-2` loses `@pending` (rule 17). `@017-outcome-3` stays pending because `order`'s quantities are fixed, and `@017-outcome-4` because nothing decrements stock yet.

### Documentation

- `contracts/cart.openapi.yaml`: checkout's replies, each with an example, and an `info.description` that no longer calls checkout a facade. The `PurchaseSubmittedExample` keeps its value as an example only. The 502 reply of the add and of the checkout each describe `product_unavailable` and `product_bad_response`, with an example of each, and a test proves each example matches a real reply. The add's `product_unavailable` no longer lists a missing `shop_id` as a cause.
- `apps/cart/README.md`: rewrite "Checkout publishes `purchase.submitted`" for the real checkout. Keep its account of the broker's timing and failure modes. The add's account and the checkout's account of their 422 and 502 replies name each error code and what it concerns. Each paragraph has at most six sentences, including the two that begin "Checkout then generates" and "A checkout that returns anything but 202" (I-002).
- `docs/services/cart.md`: "Checkout procedure" says which steps run now and which wait for their roadmap items (Judged criteria). The account of what this build runs is split by topic into paragraphs of at most six sentences, and says "generates the `purchase_id`", not "mints" (I-001).
- No ADR is expected. The zero shipping and the missing Purchase table are interim, and the roadmap already names what replaces them.
- Prose follows `docs/AUTHORING.md`.

## Revisions

### r001
Refs: I-001, I-002, L-005, L-006, L-007
- Outcome 12 now covers only a failed call. An unusable answer from the resolve gets the new Outcome 19: 502 `product_bad_response`.
- Outcome 19 makes these answers unusable: no `items` list, an element with no `sku_id` string, a `sku_id` that appears twice, and a cart SKU's entry with a missing or wrong-typed field. This replaces L-006's rules that such an answer resolves no SKU, that the first entry counts and that a stray element is ignored, and L-005 and L-007's 502 `product_unavailable` for a malformed entry.
- Outcome 11 checks the answer first: Outcome 19, then 8, 9 and 10. This replaces L-005's order.
- New Outcome 20 applies the same rules to the add, with `shop_id` as its one field.
- Judged criteria: the contract also covers Outcome 19 and 20.
- Out of scope: the add may change as Outcome 20 requires.
- Facts: `product_bad_response` joins the error codes, with the reason for it and for the order of checks.
- Facts, Tests: Outcome 19 and 20 are proved by unit tests, which replace the tests of the earlier rules.
- Facts, Documentation: the contract's 502 replies, the README's error accounts, and the paragraph lengths and wording of I-001 and I-002.
