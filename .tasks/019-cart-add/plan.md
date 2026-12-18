# Task: Hold each user's cart in a process, and add to it through `product`

Replace the add facade in `cart` with a real add. Each user has one cart, held in its own process, and the user's first successful add creates it. An add resolves the SKU through `product`, and stores the line. This covers items 19 and 20 of `roadmap.md`, and moves the API from cart ids to `/v1/users/{user_id}/cart`. Checkout stays a facade until the next task (items 21 and 22).

"The add" means `POST /v1/users/{user_id}/cart/items` with a JSON body `{"sku_id": ..., "quantity": ...}`. "Resolves" means that `cart`'s `GET /v1/skus:batchGet` call to `product` answers 200, and its `items` holds an entry whose `sku_id` equals the request's.

## Outcome

Adding:

1. An add whose SKU resolves replies 201 with a `CartItem`: the `shop_id`, `sku_id`, and the `quantity` the user's cart now holds of that SKU.
2. An add for a user who has no cart creates the cart, holding that one line.
3. An add of an SKU that the user's cart already holds adds the request's quantity to the line. The reply carries the sum.
4. An add for one user changes no other user's cart.
5. Two adds for a user with no cart, made at the same time, land in one cart. When both add the same SKU, a third add of it replies with the sum of all three quantities.
6. When the SKU does not resolve, the add replies 422 with the error code `unknown_sku`, and the cart is unchanged. This covers an id that `product` lists in `missing`, and an id that its `items` lacks for any other reason.
7. An add that fails, for any reason, does not create a cart. The user still has no cart process afterwards.
8. A body whose `sku_id` is missing or not a UUID, or whose `quantity` is missing, not an integer or less than 1, gets a 400 reply with the error code `invalid_request`, and `details` names each invalid field. `cart` makes no call to `product`.
9. A body that is not valid JSON, or is JSON but not an object, gets a 400 reply with the error code `invalid_request` and a JSON body. `cart` makes no call to `product`.
10. When the cart holds 100 distinct SKUs, an add of another SKU replies 422 with the error code `cart_full`, and the cart is unchanged. An add of an SKU the cart already holds still succeeds.
11. When the call to `product` fails, the add replies 502 with the error code `product_unavailable`, as it does today, and the cart is unchanged.
12. If a cart's process exits abnormally, that cart is gone, and no other cart changes. The user's next add creates a new cart that holds only the new line.

The rest of the API:

13. `POST /v1/users/{user_id}/cart/checkout` behaves as today's checkout facade does. It publishes the fixed `purchase.submitted`, then replies 202 with the fixed `purchase_id`, or 502 with `broker_unavailable`. It does this for any `user_id`, whether or not the user has a cart. The user's cart, if any, is unchanged afterwards.
14. `POST /v1/carts`, `POST /v1/carts/{id}/items` and `POST /v1/carts/{id}/checkout` reply 404.

The checks:

15. `scripts/check.sh` exits 0. The demo feature's scenarios `@017-outcome-2`, `@017-outcome-3` and `@017-outcome-4` still carry `@pending`.

## Judged criteria

- Each cart is one process, registered under its `user_id` in a `Registry` with unique keys, and started under a `DynamicSupervisor` (ADR-0012). The process holds the cart's lines. The router and the HTTP layer hold no cart state.
- `contracts/cart.openapi.yaml` describes the API as Outcome 1 to 14 define it. Every response the add can give, and the error code of each, appears in the contract, with an example. The contract no longer mentions `POST /v1/carts`, cart ids, or an add that "validates no input" or "ignores the answer".
- Nothing of the add facade remains in `apps/cart`, in its code, its moduledocs or its README: no fixed cart id, no echo of the request, and no passing of an unvalidated `sku_id` on to `product`. The checkout facade's text describes the new path, and still says that checkout is a facade.
- The new ADR states the decision and the reasons the user gave (Facts, "The ADR"), and records each rejected alternative listed there. It follows `docs/decisions/README.md`.
- `docs/services/cart.md` and `apps/cart/README.md` agree with the code: one cart per user, created by the first add, with no cart id, and a `CartItem` of `shop_id`, `sku_id` and `quantity`.

## Out of scope

- Any change to checkout beyond its path (Outcome 13): reading the cart, resolving lines, the stock check, minting a `purchase_id`, stopping the process, and a 404 for a user with no cart. These are items 21 and 22, the next task.
- The `uuidv7` dependency. Nothing in this task mints an id. The next task adds it.
- Snapshots, the Postgres database, an idle timeout and the drain (item 32). A cart lives until a restart, or until its process exits.
- Endpoints to remove a line, set a line's quantity, or read a cart.
- A stock check on add.
- The delivery address, the payment method, buyer auth and `/v1/me/cart`, apart from adding their roadmap lines.
- An upper bound on `quantity`, or on a line's sum.
- Any change to `apps/product`, `apps/order`, `contracts/product.openapi.yaml`, `contracts/events.md`, `rabbitmq/`, `compose.yaml`, `scripts/` or `.claude/`.

## Facts

### Decisions made while planning (user)

- A user has one cart. The path names the user, not the cart: `/v1/users/{user_id}/cart/items` and `/v1/users/{user_id}/cart/checkout`.
- A cart has no id. Nothing would address a cart by its id, so minting one would be code that nothing exercises. Item 32 settles the row key when snapshots need one. The cart's key is its `user_id`. ADR-0024 lets bookkeeping keep a natural key, and the ADR in this task says why the cart does not take a UUIDv7.
- The first successful add creates the cart. There is no create endpoint. A cart exists only as a container for SKUs, and with no idle timeout an empty process is waste, so creation as a side effect of the add is justified.
- `user_id` is any non-empty path segment, taken as the router decodes it, and compared exactly. ADR-0024 keeps it an opaque string with no constrained shape.
- The API takes no auth, so any client can write to any user's cart. The build accepts this until buyer auth exists.
- `cart` validates the add's body itself (Outcome 8 and 9), and stops passing a bad `sku_id` on to `product`.
- An add of an SKU already in the cart sums the quantities (Outcome 3).
- The add does not check stock. Checkout does (item 21).
- The cap of 100 distinct SKUs matches the 100-id limit of `GET /v1/skus:batchGet` (`contracts/product.openapi.yaml`), so checkout can resolve a cart in one call.
- A `CartItem` holds `shop_id`, `sku_id` and `quantity` only.
- Error codes: 400 `invalid_request`, 422 `unknown_sku`, 422 `cart_full`, 502 `product_unavailable`. Every error body takes the contract's `Error` schema.

### The ADR

- Add `docs/decisions/0038-*.md` and its index row. It records three things: a user has one cart, the path names the user, and the first add creates the cart. Write it after the code, as the prime directives ask (`CLAUDE.md`).
- The reasons: a cart exists only as a container for SKUs, an empty cart process is waste, and keying by user fits "a miss mints a fresh cart" (`docs/services/cart.md`) and ADR-0022.
- The rejected alternatives:
  - An explicit `POST /v1/carts` that mints a cart id, with 404 for an unknown id. Empty carts would linger with no idle timeout.
  - A `POST /v1/carts` that carries the first line in its body.
  - An add to an unknown cart id that answers with a new cart whose id differs from the one requested. A client could not tell a new cart from a cart loaded in error.
  - The path `/v1/carts/{user_id}`, which puts a user id where a reader expects a cart id.
- Consequences to record: the user in the path is trusted until buyer auth exists, and the path then likely becomes `/v1/me/cart`. When an endpoint arrives that sets something other than a line, such as the address, the rule becomes "the first write creates the cart", and a cart with no lines becomes possible. Item 32 decides the snapshot row's key.
- `docs/ARCHITECTURE.md`'s definition of Cart gains that a user has one Cart. Cite the new ADR.

### Process model

- The `Registry` and the `DynamicSupervisor` start in every environment, because the tests call the router directly. The broker and the listener stay gated on `:server` (`apps/cart/lib/cart/application.ex`).
- A cart process is not restarted after an abnormal exit (Outcome 12). A restart would bring it back empty under the same name, which is the same loss with more machinery. `docs/services/cart.md` accepts the loss of the recent edits on a crash.
- The add resolves the SKU before it starts or calls the cart process, so a failed add creates no cart (Outcome 7). Two first adds that race on creation must both reach the one process that wins the registration (Outcome 5).
- An add resolves exactly one id per call to `product`.

### Tests

- The unit tests stub `product` with `Req.Test`, and the stub serves the `SkuBatch` example from `contracts/product.openapi.yaml` (ADR-0015, `Cart.ProductContract`). For Outcome 6, use the example's `missing` id, `019dfdbc-4f70-75fd-9edf-f8c045786f4a`. For Outcome 10, build the reply from the example's items with new ids. Do not hand-write a payload.
- Outcome 5, 7, 8, 9, 10 and 12 are proved by unit tests only. The seed holds two SKUs, so a system test cannot fill a cart to 100, and Outcome 5, 7 and 12 concern the process model.
- These Outcome lines each get a system test scenario (rule 1 of `tests/system/README.md`): 1, 2, 3, 4, 6, 11 and 13. Outcome 6 uses the `SkuBatch` example's `missing` id, which the seed lacks.
- Each scenario uses a `user_id` of its own, so it stands alone (rule 10).
- Update every feature that creates a cart or checks one out, through `tests/system/support/services.py` and `features/steps/cart.py`: `adding-to-a-cart.feature`, `checkout.feature`, `order-acceptance.feature`, `resilience.feature` and `demo-flow.feature`. The `CartCreated` payload type goes from `support/events.py`.
- Follow rule 16 of `tests/system/README.md`. Remove each tag that a scenario no longer proves, such as `@002-outcome-1` for the create's reply, and tag each scenario with the Outcome lines of this task that it proves.
- The demo feature's three pending scenarios stay pending, because checkout still publishes fixed data.

### Documentation

- `contracts/cart.openapi.yaml`: the new paths, `user_id` as a path parameter, the add's responses with an example each, the checkout facade under its new path, and no `Cart` schema or `CartCreated` example. Its `info.description` states the new model.
- `apps/cart/README.md`: the new paths, what the add validates and when it calls `product`, and that a cart lives only in memory until a restart.
- `docs/services/cart.md`: the domain model (no `Cart.id`, keyed by `user_id`, and a `CartItem` of `shop_id`, `sku_id` and `quantity`), and the memory-first lifecycle (created by the first add, with no snapshot and no idle timeout yet). Cite the new ADR.
- `roadmap.md`: add two lines to the end of "After the deadline", numbered after the last:
  - Let the buyer set the delivery address on the cart through the API, and carry it on `purchase.submitted` in place of the fixed placeholder.
  - Serve the cart at `/v1/me/cart`, with the user taken from the buyer's token, once buyer auth exists.
- Prose follows `docs/AUTHORING.md`.

## Revisions

### r001
Refs: L-006
- CartItem should store `shop_id`

### r002
- Allowing the technical-writer to edit `contracts/cart.openapi.yaml` broke the agent pipeline. User reverted the file to its state at d989fef - the engineer must pick this file up and make the appropriate changes.
