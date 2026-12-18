# Log

## L-001 · decision · engineer · 2026-12-18T11:51Z
Refs: plan#outcome-9
Where: apps/cart/lib/cart/router.ex:49
What: The add reads its body itself with read_body/1 and decodes it as JSON whatever its Content-Type, in place of Plug.Parsers. A body larger than read_body's default 8 MB, or one that cannot be read, gets the same 400 invalid_request as a body that is not a JSON object. The contract's 400 says so.
Why: Plug.Parsers wraps a JSON value that is not an object in a "_json" key, so an object with a "_json" field would be indistinguishable from an array, and it raises on invalid JSON rather than letting the router reply with the Error schema. Reading the body once keeps Outcome 9's reply a JSON Error in every case, and keeps every reply of the add in the contract.
Alternatives: keep Plug.Parsers and rescue its ParseError; refuse a Content-Type other than application/json with 415, which no Outcome line names; reply 413 for an oversized body, which the contract would then have to add.

## L-002 · decision · engineer · 2026-12-18T11:51Z
Refs: plan#outcome-8
Where: apps/cart/lib/cart/item_request.ex:43
What: A sku_id counts as a UUID when it is the hyphenated 8-4-4-4-12 hex form in either case, of any version. cart lowercases it, sends the lowercase form to product, compares it with product's items in lowercase, stores it and replies with it. Braces, a urn:uuid: prefix and the 32-digit form without hyphens are "not a UUID".
Why: RFC 9562 lets a UUID's hex digits come in either case, and product answers in lowercase (ADR-0024), so an uppercase id compared as sent would never match product's items and would get a false unknown_sku. The contract's format: uuid is the hyphenated form.
Alternatives: accept only lowercase, which calls a valid uppercase UUID "not a UUID"; accept every form Go's uuid.Parse accepts, which the contract does not describe.

## L-003 · decision · engineer · 2026-12-18T11:51Z
Refs: plan#outcome-6
Where: apps/cart/lib/cart/product_client.ex:28
What: A 200 from product whose body has no items list, or is not a JSON object, counts as an SKU that does not resolve: 422 unknown_sku, not 502.
Why: The plan defines "resolves" as a 200 whose items holds an entry with the sku_id, and Outcome 6 covers "an id that its items lacks for any other reason". A body without items lacks the id.
Alternatives: treat a 200 body that breaks the SkuBatch schema as a failed call, 502 product_unavailable.

## L-004 · decision · engineer · 2026-12-18T11:51Z
Refs: plan#facts-process-model, plan#outcome-5, plan#outcome-12
Where: apps/cart/lib/cart/user_cart.ex:53
What: Cart.UserCart starts each Cart process with its first line, through DynamicSupervisor.start_child, so no Cart is ever empty. An add that gets {:already_started, pid} calls that process. When the call exits for any reason but a timeout, because the process exited after the Registry named it, the add starts or finds the Cart again, up to 3 attempts in all, and the next start creates a new Cart. The module also exposes whereis/1 and lines/1, which only the tests call, since the plan puts a read endpoint out of scope.
Why: Starting with the line means the add that wins the registration needs no second call, and a crash between start and add cannot leave an empty Cart. The Registry replaces a dead registration on the next start, so the retry is what makes Outcome 12's "next add creates a new cart" hold even before the Registry has dropped the old name. The bound stops a loop if something kills each new process.
Alternatives: start an empty process and then call it; look the name up with Registry.lookup before starting, which races; retry without a bound.

## L-005 · decision · engineer · 2026-12-18T11:51Z
Refs: plan#facts-tests, plan#outcome-11, plan#outcome-13
Where: tests/system/features/adding-to-a-cart.feature:47
What: Tags. I removed @002-outcome-1, @002-outcome-3, @016-outcome-1 and @005-outcome-11 with the create-and-echo scenario, since nothing creates a cart and the add no longer echoes. I kept @016-outcome-3 on its scenario, renamed "Adding an item to a cart publishes no purchase.submitted", because the add half of that line still holds and the create half has no endpoint left. I tagged the existing 502 outlines @019-outcome-11 (add) and @019-outcome-13 (checkout); a container whose call to product always fails cannot first hold a cart, so the "cart is unchanged" part of Outcome 11 rests on the unit tests in apps/cart/test/cart/router_test.exs. The new Outcome 13 scenario shows the cart unchanged by a later add that replies with the sum.
Why: Rule 16 of tests/system/README.md: remove each tag a scenario no longer proves, and tag each scenario with the lines it proves.
Alternatives: drop @016-outcome-3 as well; stop the run's product mid-scenario to show a cart unchanged by a 502, which changes a shared service (rule 12) for a property the unit tests already prove.

## L-006 · observation · engineer · 2026-12-18T11:51Z
What: roadmap.md item 20 still says to "store the CartItem with its shop_id", which this plan decided against (Facts: a CartItem holds sku_id and quantity only). The plan asks only for two new lines in roadmap.md, so I left item 20 as it is.
Evidence: roadmap.md:61; .tasks/019-cart-add/plan.md, Facts, "A CartItem holds sku_id and quantity only".

## L-007 · decision · technical-writer · 2026-12-18T11:56Z
Refs: plan#the-adr
Where: docs/decisions/0038-one-cart-per-user-created-by-the-first-add.md
What: Wrote ADR-0038, updated docs/services/cart.md, docs/ARCHITECTURE.md and the ADR index. The README, contract and roadmap were already updated by the engineer and match the code diff.
Why: The plan's "The ADR" and "Documentation" sections.
Alternatives: none

## L-008 · ruling · reviewer · 2026-12-18T12:03Z
Refs: L-001
Verdict: accept

## L-009 · ruling · reviewer · 2026-12-18T12:03Z
Refs: L-002
Verdict: accept

## L-010 · ruling · reviewer · 2026-12-18T12:03Z
Refs: L-003
Verdict: accept

## L-011 · ruling · reviewer · 2026-12-18T12:03Z
Refs: L-004
Verdict: accept

## L-012 · ruling · reviewer · 2026-12-18T12:03Z
Refs: L-005
Verdict: accept

## L-013 · ruling · reviewer · 2026-12-18T12:03Z
Refs: L-007
Verdict: accept

## L-014 · decision · engineer · 2026-12-18T12:20Z
Refs: r001, plan#outcome-1
Where: apps/cart/lib/cart/router.ex:93
What: The add's 201 reply carries the stored shop_id beside sku_id and quantity, and the contract's CartItem schema requires shop_id, with shop_id "shop_42" in the CartItemAdded example. cart stores each line as its shop_id and quantity, keyed by sku_id, in the Cart process.
Why: r001 makes shop_id part of a CartItem, and Outcome 1 says the add replies with "a CartItem". Leaving it out of the reply would give the contract's CartItem schema a different shape from the CartItem that cart stores and docs/services/cart.md defines.
Alternatives: store shop_id in the process only, and keep the reply to sku_id and quantity, the literal list in Outcome 1.

## L-015 · decision · engineer · 2026-12-18T12:20Z
Refs: r001
Where: apps/cart/lib/cart/user_cart.ex:118
What: An add of an SKU the Cart already holds sums the quantity and replaces the line's shop_id with the one product gave on this add.
Why: Each add resolves the SKU again, so the latest answer is product's current view. An SKU belongs to one product, and a product to one shop, so in practice the two are the same.
Alternatives: keep the shop_id of the first add; refuse the add when the shop_id differs, which no Outcome line names.

## L-016 · decision · engineer · 2026-12-18T12:20Z
Refs: r001, plan#outcome-11
Where: apps/cart/lib/cart/product_client.ex:43
What: When product answers 200 and its entry for the SKU has no shop_id, or one that is not a string, the add replies 502 product_unavailable, logs one warning starting "product batchGet failed", and leaves the Cart unchanged, creating none. The contract's 502 says so.
Why: The SKU resolves by the plan's definition, so 422 unknown_sku would be false, yet cart cannot store a line without its shop_id. The SkuBatch schema requires shop_id as a string, so the answer breaks the contract, which is a failed call to product.
Alternatives: 422 unknown_sku, as L-003 does for a 200 with no items list; store the line with no shop_id.

## L-017 · observation · engineer · 2026-12-18T12:20Z
What: r001 makes docs/services/cart.md's CartItem stale: it still says a CartItem is sku_id and quantity, and that cart fetches the shop_id from product at checkout. ADR-0038 and docs/ARCHITECTURE.md may need the same check. docs/ is outside the engineer's paths, so I left them for the technical writer. L-006 is settled: roadmap.md item 20 now matches the code.
Evidence: docs/services/cart.md:22; apps/cart/lib/cart/user_cart.ex.

## L-018 · decision · technical-writer · 2026-12-18T12:24Z
Refs: r001, L-014, I-001
Where: docs/services/cart.md
What: Updated docs/services/cart.md's CartItem to sku_id, shop_id and quantity, and split the over-long README paragraph and the contract's info.description (I-001). ADR-0038 needs no change, since it does not name the CartItem's fields.
Why: r001 and L-014 put shop_id on the CartItem; AUTHORING.md limits paragraphs to six sentences.
Alternatives: none

## L-019 · none · technical-writer · 2026-12-18T12:24Z
Refs: r001, L-014, L-018, I-001

## L-020 · decision · engineer · 2026-12-18T13:47Z
Refs: r002, I-001
Where: contracts/cart.openapi.yaml:5
What: Under r002 I made the contract's part of I-001 again: info.description splits into three paragraphs (the Cart model and auth, the add, the checkout facade), with the same sentences the technical writer's e0b4eff version had. I also split the add's description into two paragraphs, since it held eight sentences, and rewrapped two ragged lines. No schema, example or response changed.
Why: r002 hands the contract back to the engineer after the revert of the writer's edit, and I-001 cites docs/AUTHORING.md's limit of six sentences a paragraph. The add's description breaks the same limit.
Alternatives: restore e0b4eff's text exactly, which leaves the add's eight-sentence paragraph; leave the file at d989fef, which leaves I-001 open on the contract.

## L-021 · none · technical-writer · 2026-12-18T13:48Z
Refs: r002, L-018, L-020, I-001

## L-022 · ruling · reviewer · 2026-12-18T13:53Z
Refs: L-014
Verdict: accept

## L-023 · ruling · reviewer · 2026-12-18T13:53Z
Refs: L-015
Verdict: accept

## L-024 · ruling · reviewer · 2026-12-18T13:53Z
Refs: L-016
Verdict: accept

## L-025 · ruling · reviewer · 2026-12-18T13:53Z
Refs: L-018
Verdict: accept

## L-026 · ruling · reviewer · 2026-12-18T13:53Z
Refs: L-020
Verdict: accept

## L-027 · observation · reviewer · 2026-12-18T13:53Z
What: r001 ("CartItem should store shop_id") did not change the plan's other sections, which still say the opposite: Outcome 1 lists the reply as "the sku_id, and the quantity", Facts says "A CartItem holds sku_id and quantity only", Out of scope lists "Storing shop_id, or any other resolved field, on a CartItem", and the fifth judged criterion and the Documentation section describe "a CartItem of sku_id and quantity". This review read r001 as overriding those lines, accepted L-014 (the reply carries shop_id), and judged the docs against sku_id, shop_id and quantity. The plan should be brought in line with r001 so it reads as one thing.
Evidence: .tasks/019-cart-add/plan.md:11, :39, :50, :66, :100-102 against :110-112.
