# Task: A pending system test for the demo flow

Add `tests/system/features/demo-flow.feature`, which walks the demo flow of the roadmap's objective through the public APIs, one scenario per check. Every scenario is marked `@pending`, because each service is still a facade, and each fails today at the check it makes. Add the support for the marker, and the two Conventions rules that govern the marker and this feature.

"Shop A's SKU" and "shop B's SKU" mean the first and the second item in the `SkuBatch` example of `contracts/product.openapi.yaml`. "The demo feature" means `tests/system/features/demo-flow.feature`. "A pending scenario" means a scenario tagged `@pending`. "The flow" means: a client creates a cart, adds 2 of shop A's SKU and 3 of shop B's SKU to it, and checks it out.

## Outcome
1. A scenario in the demo feature lists the catalogue with `GET /v1/products`, and asserts that the reply is 200 and holds the product of shop A's SKU and the product of shop B's SKU.
2. A scenario in the demo feature walks the flow, and asserts that the checkout replies 202 with a lowercase UUIDv7 `purchase_id`, that exactly one `purchase.submitted` with that `purchase_id` reaches a test queue, and that its lines are exactly shop A's SKU with quantity 2 and shop B's SKU with quantity 3, each with the `shop_id` the `SkuBatch` example gives it.
3. A scenario in the demo feature walks the flow, and asserts that exactly one `order.accepted` for each of the two shops carries the `purchase_id` the checkout returned, and that each carries the SKU ids and quantities the client added for its shop, and no others.
4. A scenario in the demo feature reads the `available_quantity` of shop A's SKU and shop B's SKU from `GET /v1/skus:batchGet`, walks the flow, and asserts that each falls by the quantity ordered, 2 and 3, and stays at that value for the settle window.
5. Each scenario in the demo feature is tagged `@pending`, and each fails today with an assertion at its last Then step. The reviewer confirms this from the run's output.
6. A pending scenario that fails does not fail the run. `tests/system/run.sh` exits 0 when every scenario that is not pending passes, and every pending scenario fails.
7. A pending scenario that passes fails the run, and the run's output names it and says to remove its `@pending` tag.
8. A pending scenario with an undefined step fails the run.
9. The run's output names each pending scenario that failed as expected, apart from the scenarios that passed and failed.
10. A test of the support layer proves Outcome 6, 7 and 8 for the logic that decides a pending scenario's result.
11. `tests/system/run.sh` exits 0. Every scenario outside the demo feature passes, and the run reports no skipped scenario, and no skipped step outside a pending scenario.
12. `tests/system/check-code.sh` exits 0.
13. `tests/system/README.md` holds rules 17 and 18 from Facts at the end of its Conventions section, and rules 1 to 16 keep their numbers and their text, except that rule 10 points to rule 18.

## Judged criteria
- The demo feature only observes. Its steps call what a buyer's client would call (`GET /v1/products`, `GET /v1/skus:batchGet` and `cart`'s API), declare test queues, and read the management API. They write to no database, publish no message, and start, stop or reconfigure no container.
- The demo feature reads as the flow a buyer walks. It names the shops as shop A and shop B, and holds no id, shop id, token, URL or wait. The quantities 2 and 3 are the only values it names.
- Each expected value comes from the `SkuBatch` example or a literal, never from the reply under test (rule 8). The stock check compares the value after with the value read before, minus a literal quantity.
- Each scenario in the demo feature stands alone: it walks the flow itself, and passes or fails the same when run alone (rule 10, as rule 18 qualifies it).
- Rules 17 and 18 state the decisions in Facts, without changing their meaning, so that an engineer who has read no task plan can follow them and a reviewer can cite them.
- The logic that decides a pending scenario's result lives in `support/`, and `features/environment.py` only calls it.

## Out of scope
- A scenario that checks that each checkout gets a `purchase_id` of its own. Item 21's task adds it (user, planning).
- Reading the Orders in `order`'s database. Roadmap item 37 adds that check (user, planning).
- Any change under `apps/`, `contracts/`, `rabbitmq/`, `scripts/` or `.claude/`, or to `compose.yaml` or `roadmap.md`. This includes the `available_quantity` of 0 that the `SkuBatch` example gives shop B's SKU (Facts).
- Any change to another feature file, or to what an existing step asserts. A step module or a support function may gain code, and the demo feature may reuse an existing step whose behaviour fits the judged criteria.
- Seeding the catalogue or the stock, or reaching an SKU through the catalogue (items 17 and 30).
- A CI workflow (item 15).
- A step-level pending marker, or excluding pending scenarios from the run by tag.

## Facts

### The scenarios
- The user agreed this shape while planning. The engineer may reword a step to fit the existing step vocabulary, provided the scenario makes the same check.

```gherkin
Feature: The demo flow
  A buyer lists the catalogue, adds SKUs from two shops to a cart and submits
  the Purchase. Each shop accepts its Order, and the stock of each SKU falls
  by the quantity ordered. This feature observes the stack and sets up none of it.

  Background:
    Given cart is connected to the broker
    And order and product have handled every message published before

  @pending @017-outcome-1
  Scenario: The catalogue lists the product of each SKU the buyer will add
    When a client lists the catalogue
    Then the list replies 200 and holds the product of shop A's SKU and of shop B's SKU

  @pending @017-outcome-2
  Scenario: The Purchase holds the SKUs and quantities the buyer added
    Given a test queue bound to fennel.events with routing key purchase.submitted
    When a client adds 2 of shop A's SKU and 3 of shop B's SKU to a cart and checks it out
    Then the checkout replies 202 with a lowercase UUIDv7 purchase_id
    And exactly one purchase.submitted with that purchase_id reaches the test queue
    And its lines are the SKUs and quantities the client added, each with its shop

  @pending @017-outcome-3
  Scenario: Each shop accepts one Order holding its own lines
    Given a test queue bound to fennel.events with routing key order.accepted
    When a client adds 2 of shop A's SKU and 3 of shop B's SKU to a cart and checks it out
    Then exactly one order.accepted for each of the two shops carries that purchase_id
    And each carries the SKU ids and quantities the client added for its shop

  @pending @017-outcome-4
  Scenario: The stock of each SKU falls by the quantity ordered
    Given the available quantity of shop A's SKU and of shop B's SKU, as product reports it
    When a client adds 2 of shop A's SKU and 3 of shop B's SKU to a cart and checks it out
    Then the available quantity of each SKU falls by the quantity ordered
```

- Why each fails today, and the roadmap items that make it pass. The task that makes a scenario pass removes its `@pending` tag (roadmap, Phase 3).

| Outcome | Fails today because | Passes after |
|---|---|---|
| 1 | `GET /v1/products` reads `product-db`, which the stack does not seed, so the list is empty | item 17 |
| 2 | `cart` publishes fixed lines with quantities 1 and 2 (`apps/cart/lib/cart/checkout.ex:89`, `:98`) | items 20 to 22 |
| 3 | `order` publishes fixed lines. Its fixed `purchase_id` matches `cart`'s fixed one, so the quantities fail, not the `purchase_id` | items 24 and 25 |
| 4 | `GET /v1/skus:batchGet` serves the fixed example, so the stock never moves | items 16, 18 and 26 |

### The data
- Shop A's SKU is `019df244-fa20-72b6-a1cf-300ff7354d1d` of product `019df242-3b00-7b38-a574-35b288b2eef2` in `shop_42`. Shop B's SKU is `019dfdbc-4f70-7952-bc65-165ee40433e7` of product `019dfdbc-4f70-7746-b01b-05c48c3c3156` in `shop_7`. Step code reads them from the example through `support/contracts.py`, and holds none of them as a literal (user, planning; rule 8).
- The quantities are 2 for shop A's SKU and 3 for shop B's. They differ from the 1 and 2 that `cart`'s facade publishes, so the facade cannot pass by coincidence (user, planning).
- `GET /v1/products` and `GET /v1/skus:batchGet` need a bearer token that `product` accepts (`contracts/product.openapi.yaml`). The list reply holds the products in `items`.
- The `SkuBatch` example gives shop B's SKU an `available_quantity` of 0. Once item 21 checks stock at checkout, the flow needs a seed with enough stock for every checkout in one run. Item 17 settles the seed, and the user changes the example if needed. Not this task (user, planning).

### Observing, not setting up
- The demo feature observes the stack and controls none of it. It reads the state before, walks the flow and reads the state after. Every other feature keeps rules 10 and 12: it sets up its own state and restores what it changes (user, planning).
- The stock check therefore relies on the stack's own stock, and measures the change across the flow, not an absolute value. It polls `GET /v1/skus:batchGet` until both quantities reach the expected values or `EVENT_TIMEOUT` passes. It then asserts the values on what the poll returns (rule 7), and asserts they hold for `SETTLE_WINDOW`, so a second decrement fails the check, in the spirit of rule 6.
- The existing step `order has handled every Purchase submitted before` publishes a `purchase.submitted` (`features/steps/order.py:76`). Once `order` and `product` are real, that publish creates Orders and moves stock, so the demo feature must not use it. The Background's second step waits, through the management API, until `order.purchase.submitted` and `product.order.accepted` both hold no ready and no unacknowledged message throughout `SETTLE_WINDOW`, or fails after `EVENT_TIMEOUT`. The wait must be a multiple of RabbitMQ's management API refresh (5 seconds by default). `order` acks a `purchase.submitted` before it publishes its `order.accepted` (`contracts/events.md`, consumer behaviour of `order`), so an empty queue alone does not prove that the work has finished. The settle window covers that gap (planning).
- Scenario 3 overlaps `order-acceptance.feature`, which checks `order.accepted` against `purchase.submitted`. The demo checks it against what the buyer added to the cart. Both stay (user, planning).

### The pending marker
- A pending scenario must fail, and the run fails if one passes. The user chose this over undefined steps, which would keep `scripts/check.sh` red for every task until the build-out ends, and over excluding scenarios by tag, which reports them as skipped (user, planning).
- The marker counts any failure as expected. It does not check where or why the scenario fails, because the build-out task that removes the marker sees a scenario failing for the wrong reason. Outcome 5 checks once, at this task's review, that each fails for the right reason today (user, planning).
- behave has no pending state, so the engineer picks the mechanism and records it. It must keep behave's handling of undefined steps (Outcome 8). Steps after a pending scenario's failing step may report as skipped (Outcome 11).

### The new Conventions rules
- Rule 17, under a new heading `Pending checks:` after rule 16: a scenario that asserts target behaviour that the stack does not yet meet carries `@pending`. The run expects it to fail, and fails if it passes. The task whose change makes it pass removes the tag in the same change. Never mark a scenario pending to hide a failure the task should fix.
- Rule 18, under the same heading: the demo feature is the only feature that observes the stack rather than setting it up. It walks the flow through the APIs a buyer's client calls, publishes nothing, and writes nothing. It measures the change across the flow, and waits for earlier work to finish without causing any. Rules 10 and 12 bind every other feature in full.
- Rule 10 gains one clause that names rule 18 as its only exception.

### Ownership and checks
- `scripts/check.sh` needs no change: `tests/system/run.sh` runs every feature, and `tests/system/check-code.sh` runs the support layer's tests (user, planning).
- The user added roadmap item 37, for the check in `order`'s database, before planning ended.
- Main was at `8dd6221` when planning ended, with task 016 merged.
- Prose follows `docs/AUTHORING.md`.

## Revisions

### r001
Refs: I-001, I-002
- Specified a time for the Background step's wait period.
- Utilising a behave Rule is out-of-scope for @pending features where a failure is the expected state.
