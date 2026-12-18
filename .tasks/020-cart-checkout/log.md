# Log

## L-001 · decision · engineer · 2026-12-18T15:13Z
Refs: plan#outcome-17
Where: apps/cart/lib/cart/product_client.ex:30
What: Each call to product runs in a task under a new Cart.TaskSupervisor, and the caller kills it at the deadline (Task.yield then Task.shutdown :brutal_kill), so 10 seconds is a hard bound. Within it, an attempt waits 2 s to connect and 2.5 s for the response, the client makes at most 3 attempts (max_retries 2), with waits of 0.5 s and 1 s. Setting retry_delay makes Req ignore Retry-After. Three attempts that each time out take 9 s; anything slower is cut at 10 s and logged as "no answer within 10000 ms".
Why: The Facts leave the timeouts and retries to the agent. Per-attempt timeouts alone cannot bound the total (connect plus receive per attempt, plus a Retry-After header), so the hard stop is what guarantees "counting every attempt, retry and wait".
Alternatives: per-attempt timeouts only, sized to sum under 10 s (no hard guarantee, Retry-After can exceed it); a Req retry function that checks the time left (more code, still no bound on one slow attempt).

## L-002 · decision · engineer · 2026-12-18T15:13Z
Refs: plan#outcome-17, plan Facts Process (The 10-second limit holds in the release)
Where: apps/cart/config/config.exs:9
What: The deadline is the :product_deadline config, 10_000 in config.exs for every environment, and 1_000 in the test block. Cart.RuntimeConfigTest reads config.exs and runtime.exs for :prod and asserts 10_000. The deadline tests that wait it out (Cart.ProductClientDeadlineTest) run sync, because capture_log reads the whole node's log.
Why: The Facts allow a test to shorten the limit through config, and require a test that proves the release's value.
Alternatives: a module attribute default in ProductClient with a config override only in tests (the release value would then not be visible in config).

## L-003 · decision · engineer · 2026-12-18T15:13Z
Refs: plan#outcome-15, plan#outcome-16, plan Facts Process (The router's call into the process must not give up)
Where: apps/cart/lib/cart/user_cart.ex:85
What: The add's, the checkout's and lines/1's calls into the cart process use an :infinity timeout. The catch on the add (retry) and on the checkout (404) both exclude :timeout.
Why: A queued add can wait behind more than one failing checkout (each up to about 16 s), so no fixed bound is long enough. Every step in the process is bounded (product deadline, broker 6 s), so the process always answers. A caught timeout would leave the message in the mailbox, so a retried add could land twice and a "404" checkout could still publish.
Alternatives: a fixed bound such as 18 s (fails an add queued behind two slow checkouts).

## L-004 · decision · engineer · 2026-12-18T15:13Z
Refs: plan#outcome-6, plan#outcome-16
Where: apps/cart/lib/cart/user_cart.ex:195
What: On a successful checkout the process calls Registry.unregister for its user_id before it replies and stops normally. The process state became %{user_id, lines} to know the key.
Why: The user has no cart once the client holds the 202, and an add arriving after that starts a new cart at once instead of retrying against a process the Registry still names. Without it the add's three attempts depend on how fast the Registry drops the dead pid.
Alternatives: rely on the Registry's own cleanup after the exit and the add's retries.

## L-005 · decision · engineer · 2026-12-18T15:13Z
Refs: plan#outcome-11, plan#outcome-12
Where: apps/cart/lib/cart/checkout.ex:78
What: Checkout checks in this order: the call fails (502 product_unavailable), an SKU is missing from items (422 unknown_sku), an entry lacks a needed field (502 product_unavailable), mixed currency (422), short stock (409).
Why: Outcome 11 orders 8, 9 and 10 but says nothing of where Outcome 12's malformed entry falls. unknown_sku needs only the sku_id, as the add checks presence before shop_id; currency and stock cannot be judged without the fields, so the field check sits before them.
Alternatives: field check first, before unknown_sku.

## L-006 · decision · engineer · 2026-12-18T15:13Z
Refs: plan#outcome-8, plan#outcome-12
Where: apps/cart/lib/cart/checkout.ex:108
What: A 200 answer with no items list (missing, or not a list) resolves no SKU, so checkout replies 422 unknown_sku listing every SKU. When items hold one sku_id twice, the first entry counts. An entry with no sku_id string is ignored.
Why: The add already treats these answers as unknown_sku, and its tests prove it; checkout reads product the same way.
Alternatives: 502 product_unavailable for an answer with no items list, as a broken contract.

## L-007 · decision · engineer · 2026-12-18T15:13Z
Refs: plan#outcome-2, plan#outcome-12
Where: apps/cart/lib/cart/checkout.ex:162
What: An entry's fields must have the SkuBatch types: shop_id, sku_code, name, price.amount and price.currency strings, available_quantity an integer, description a string when present. Any other type, a null description included, replies 502 product_unavailable. Checkout does not check the format of the amount or the currency code.
Why: Outcome 12 says "lacks a field"; a field of the wrong type would break the event schema or the stock comparison, which is as useless as a missing one. Format checks go beyond the plan.
Alternatives: treat a null description as absent; validate the amount's four decimal places and the currency pattern.

## L-008 · decision · engineer · 2026-12-18T15:13Z
Refs: plan#outcome-2, plan#outcome-4, plan#outcome-8, plan#outcome-10
Where: apps/cart/lib/cart/checkout.ex:78
What: The event's lines, the shipping lines, and the details of unknown_sku and insufficient_stock are in sku_id order.
Why: The plan sets no order, and the cart holds a map, whose order past 32 keys is not stable. sku_id order makes the replies and the event deterministic.
Alternatives: the order of the adds (needs the cart to track insertion order).

## L-009 · decision · engineer · 2026-12-18T15:13Z
Refs: plan#outcome-5
Where: apps/cart/lib/cart/checkout.ex:190
What: occurred_at is taken when the event is built, after the resolve and the checks, just before the publish.
Why: "the time of the checkout" is a span of up to 10 s of resolve; the moment of submission is the fact the event records.
Alternatives: the time the checkout request arrived.

## L-010 · decision · engineer · 2026-12-18T15:13Z
Refs: plan Judged criteria (contracts/cart.openapi.yaml), plan Facts Decisions (error codes)
Where: contracts/cart.openapi.yaml:114
What: New examples CartNotFound, CheckoutUnknownSku, MixedCurrency and InsufficientStock, with the messages "The user has no cart.", "The product service does not know an SKU in the cart.", "The SKUs in the cart carry more than one currency." and "The product service reports less stock than the cart holds of an SKU.". The details ids are the SkuBatch example's missing id and its zero-stock SKU, so a test reproduces each example. Checkout's product_unavailable and broker_unavailable reuse the add's messages and examples. The add's 502 description now names the 10-second limit.
Why: The plan fixes the codes and statuses but not the messages or example names; the add's unknown_sku message names one SKU, and checkout's can concern several and carries details.
Alternatives: reuse the add's UnknownSku example and message.

## L-011 · decision · engineer · 2026-12-18T15:13Z
Refs: plan Facts Tests (Every scenario that checks out must first add), plan Facts Tests (Follow rule 16)
Where: tests/system/features/checkout.feature:27
What: Tags: the rewritten line scenario drops @016-outcome-5, @007-outcome-8 and @007-outcome-9 (fixed lines and the ShippingQuote shipping no longer hold) and keeps @007-outcome-10; the 502 outline drops @019-outcome-13 and gains @020-outcome-13; @016-outcome-4 gains @020-outcome-1. New steps: "user X's cart also holds", "user X's cart on that container holds", "user X's cart holds more of shop A's SKU than product has available". The resilience outline gains "Given product resolves SKUs", and its cart step adds before it checks out. The placeholder address is checked against the purchase.submitted example in contracts/events.md, which holds the same address. read_stock and stock moved from steps/product.py to support/services.py so cart steps can read the available quantity.
Why: Rule 16 and rule 8; each checkout now needs a cart, and the stock helpers are support code that two step modules use.
Alternatives: keep @007-outcome-8, whose literal text the scenario still meets with a cart of A and B.

## L-012 · decision · engineer · 2026-12-18T15:13Z
Refs: plan Facts Tests (stub product with Req.Test)
Where: apps/cart/test/cart/checkout_test.exs:160
What: The checkout tests call Req.Test.allow for each cart process, because the process starts under the DynamicSupervisor and is not one of the test's callers. They build every product answer from the SkuBatch example with available_quantity set to 10, since the example reports 0 of the second SKU, and change single fields where a test needs it.
Why: Checkout's call to product runs in the cart process, so the test's private stub is not visible there otherwise.
Alternatives: Req.Test shared mode for the module.

## L-013 · observation · engineer · 2026-12-18T15:13Z
What: The uuidv7 package that the plan names (1.0.0) depends on ecto, which pulls ecto and decimal into cart's release although cart has no database.
Evidence: apps/cart/mix.lock adds "ecto" 3.15.0 and "decimal" 3.2.1 as non-optional dependencies of "uuidv7" 1.0.0; UUIDv7.generate/0 calls Ecto.UUID.cast!/1.

## L-014 · observation · engineer · 2026-12-18T15:13Z
What: docs/services/cart.md names a Product.Client behaviour with Mox for the logic tests, which does not exist; cart stubs product with Req.Test only. Its Persistence section also describes a Postgres database cart does not have yet. The "Checkout procedure" section needs the update the plan's Judged criteria ask for, which is outside the engineer's paths.
Evidence: docs/services/cart.md "Product API dependency" and "Persistence"; grep finds no Product.Client or Mox in apps/cart.

## L-015 · none · technical-writer · 2026-12-18T15:14Z
Refs: plan#documentation, L-005, L-010

## L-016 · ruling · reviewer · 2026-12-18T15:21Z
Refs: L-001
Verdict: accept

## L-017 · ruling · reviewer · 2026-12-18T15:21Z
Refs: L-002
Verdict: accept

## L-018 · ruling · reviewer · 2026-12-18T15:21Z
Refs: L-003
Verdict: accept

## L-019 · ruling · reviewer · 2026-12-18T15:21Z
Refs: L-004
Verdict: accept

## L-020 · ruling · reviewer · 2026-12-18T15:21Z
Refs: L-005
Verdict: accept

## L-021 · ruling · reviewer · 2026-12-18T15:21Z
Refs: L-006
Verdict: accept

## L-022 · ruling · reviewer · 2026-12-18T15:21Z
Refs: L-007
Verdict: accept

## L-023 · ruling · reviewer · 2026-12-18T15:21Z
Refs: L-008
Verdict: accept

## L-024 · ruling · reviewer · 2026-12-18T15:21Z
Refs: L-009
Verdict: accept

## L-025 · ruling · reviewer · 2026-12-18T15:21Z
Refs: L-010
Verdict: accept

## L-026 · ruling · reviewer · 2026-12-18T15:21Z
Refs: L-011
Verdict: accept

## L-027 · ruling · reviewer · 2026-12-18T15:21Z
Refs: L-012
Verdict: accept

## L-028 · observation · reviewer · 2026-12-18T15:21Z
What: apps/order/README.md still says order publishes its two fixed order.accepted messages "one for each shop of the fixed Purchase that `cart` publishes". After this task cart publishes no fixed Purchase, so the sentence is now wrong, but the plan puts apps/order out of scope, so this task cannot correct it. Items 24 and 25 replace order's fixed messages and would rewrite the paragraph.
Evidence: apps/order/README.md:5; apps/cart/lib/cart/checkout.ex builds the event's data from the Cart and product's answer.

## L-029 · decision · engineer · 2026-12-18T16:54Z
Refs: plan#outcome-19, plan#outcome-20, r001
Where: apps/cart/lib/cart/product_client.ex:95
What: One function, Cart.ProductClient.resolve_all/2, reads a batchGet answer for both the add (through resolve/1, with a shop_id reader) and checkout (with a reader of every field Outcome 2 and 10 need). It returns {:error, :bad_response}, and checks the rules in this order: no items list, an element with no sku_id string, a repeated sku_id, then the entry of each requested id, in sku_id order. It logs the first rule broken, once, as "product batchGet answer unusable: <rule>", naming the repeated sku_id, or the entry's sku_id and the field ("price.amount", "price.currency" for the nested fields). The checks that read the log sit in a new sync module, Cart.ProductClientAnswerTest, and in the sync checkout tests, because capture_log reads the whole node's log and the async router tests log unusable answers too.
Why: Outcome 20 says the add's rules are those of Outcome 19, so one reader keeps them the same. The plan requires a log of which rule broke, but sets no wording or order among the rules.
Alternatives: keep separate readers in Cart.Checkout and in resolve/1; log every rule an answer breaks, not the first.

## L-030 · decision · engineer · 2026-12-18T16:54Z
Refs: plan#outcome-19, plan#outcome-20
Where: apps/cart/lib/cart/product_client.ex:131
What: A body that is not a JSON object (a list, a string) counts as "no items list". An element of items that is not an object counts as "no sku_id string". A repeated sku_id makes the answer unusable whether or not the cart holds that id. A price that is not an object is a wrong-typed field, logged as "price".
Why: Outcome 19 names the rules by what the answer lacks; each of these cases lacks the thing the rule names. Outcome 19's "one sku_id appears more than once" names no exception for ids the cart does not hold.
Alternatives: treat a repeated id the cart does not hold as an ignored entry.

## L-031 · decision · engineer · 2026-12-18T16:54Z
Refs: plan Facts Documentation (contracts/cart.openapi.yaml), plan Facts Decisions (error codes)
Where: contracts/cart.openapi.yaml:357
What: The new example is ProductBadResponse, with the message "The product service gave an answer that breaks its contract." and no details, shared by the add's and checkout's 502. The 502 examples of the add are now named productUnavailable and productBadResponse (the add's was "default"). ProductUnavailable's summary drops "or its answer lacks a field".
Why: The plan fixes the code and status but not the message or the example names; the reply never passes on product's answer, so it carries no details of the rule, which the log holds.
Alternatives: details naming the broken rule in the reply.

## L-032 · none · technical-writer · 2026-12-18T16:54Z
Refs: I-001

## L-033 · ruling · reviewer · 2026-12-18T16:59Z
Refs: L-029
Verdict: accept

## L-034 · ruling · reviewer · 2026-12-18T16:59Z
Refs: L-030
Verdict: accept

## L-035 · ruling · reviewer · 2026-12-18T16:59Z
Refs: L-031
Verdict: accept
