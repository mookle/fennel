# Log

## L-001 · decision · engineer · 2026-12-18T17:32Z
Refs: plan#facts
Where: apps/order/config/config.exs:8
What: Configure Postgrex to encode and decode jsonb with Elixir's built-in JSON module.
Why: The delivery_address column is jsonb (Schema), and Postgrex defaults to Jason, which order does not depend on. JSON ships with Elixir 1.18+, so the release gains no dependency.
Alternatives: add jason as a dependency (a new dependency the plan does not list); store the address as text and encode it by hand.

## L-002 · decision · engineer · 2026-12-18T17:32Z
Refs: plan#outcome-3, plan#outcome-7
Where: apps/order/lib/order/transition.ex:96
What: A new status row takes the current time, or one microsecond after the Order's latest row when the clock reads no later than that. The latest status is the row with the latest created_at, then the greatest id.
Why: Outcome 3 needs placed strictly earlier than any other row, and "latest status" must be unambiguous if two rows land in the same microsecond or the clock steps back. Every timestamp is truncated to microseconds so the published accepted_at equals the stored value exactly.
Alternatives: plain utc_now (a backward clock step could make an accepted Order read as placed again); order by id alone (the uuidv7 package does not promise monotonic ids within a millisecond).

## L-003 · decision · engineer · 2026-12-18T17:32Z
Refs: plan#valid-messages, plan#outcome-14
Where: apps/order/lib/order/purchase.ex:202
What: The checks take values literally: an empty string is a present string (so user_id "" and shop_id "" are valid), and an optional field that is present must not be null (description: null, delivery_address.name: null are invalid). quantity accepts only a JSON integer, not "1" or 1.0. The reason is "data.<path> <message>", for the first error of a depth-first walk: an object's own checks before the objects it holds, each in the order it ran, and the cross-field checks (currency, repeated sku_id, shipping lines) only once every field passes.
Why: The contract types each field as string or integer with no null, and ADR-0024 says user_id and shop_id are any string. Ecto's defaults would turn "" into nil, cast "1" to 1 and treat a blank string as missing, each of which would loosen or tighten the schema.
Alternatives: Ecto's default empty_values and validate_required (rejects "" ids, contrary to ADR-0024); accept null for optional fields (the schema says string).

## L-004 · decision · engineer · 2026-12-18T17:32Z
Refs: plan#judged-criteria, plan#outcome-9
Where: apps/order/lib/order/consumer.ex:79
What: The policy seam is a :policy option of Order.Consumer, a function of one Order that returns :accept or {:reject, reason}, defaulting to &Order.Acceptance.policy/1. Order.Acceptance.run/2 takes it as an argument. An Order that is no longer placed when its change runs keeps its status, and run/2 treats the refusal as done.
Why: A function passed in is the narrowest seam a test can replace without application config, and the reason a rejection stores comes from the policy, as Outcome 9 says.
Alternatives: an application env key naming a policy module (global, so tests could not run a rejecting policy beside the default); raise on a refusal (a concurrent change is not a fault).

## L-005 · decision · engineer · 2026-12-18T17:32Z
Refs: plan#tests, plan#outcome-5
Where: apps/order/test/test_helper.exs:4
What: test_helper.exs runs Order.Release.migrate/0 before ExUnit starts, with the logger at warning level for the migration only, and raises its reason if the database does not answer. The failed-write tests make Postgres refuse a NUL character in the second shop's OrderSku description.
Why: The plan lets test_helper run the migrations, and Release.migrate already checks the database and runs them. A NUL byte is a real write failure from Postgres after earlier writes of the same transaction, so the rollback is proved, not simulated.
Alternatives: a mix test alias for ecto.migrate; an oversize quantity (fails in Postgrex's encoder, client-side, not as a database write).

## L-006 · decision · engineer · 2026-12-18T17:32Z
Refs: plan#tests
Where: tests/system/features/order-acceptance.feature:6
What: Remove @010-outcome-2, @010-outcome-3 and @010-outcome-6 from the checkout scenario, and keep @010-outcome-4, -5 and -15 and @016-outcome-7.
Why: Rule 16. Those three state the facade's fixed behaviour: exactly two messages for any valid message, always shop_42 and shop_7, and fixed lines. order now publishes one per shop of the Purchase with its own lines, so the scenario no longer proves them. The other three still hold as written.
Alternatives: keep every tag (the scenario would claim fixed behaviour that is gone).

## L-007 · decision · engineer · 2026-12-18T17:32Z
Refs: plan#outcome-7, plan#outcome-14, plan#tests
Where: tests/system/features/unhandled-messages.feature:35
What: Beyond the plan's listed scenarios, add a step to the Outcome 1/7 scenario that checks accepted_at equals occurred_at and each envelope id is a distinct lowercase UUIDv7, and add a scenario outline, tagged @021-outcome-14, that proves order publishes no order.accepted for the two invalid purchase.submitted rows. The dead-letter rows sit in their own Examples block tagged @021-outcome-14.
Why: Outcome 7 and 14 each claim more than the listed steps check (the shared time, publishes nothing), and both parts are observable through the broker. A tagged Examples block keeps the 016 rows untagged for 021.
Alternatives: leave those parts to the unit tests alone.

## L-008 · decision · engineer · 2026-12-18T17:32Z
Refs: plan#outcome-8
Where: tests/system/features/steps/order.py:326
What: The @016-outcome-9 step's matcher skips any dead-lettered message that does not decode as a PurchaseSubmitted, rather than fail on it.
Why: The dead-letter queue now also holds the invalid purchase.submitted messages of the Outcome 14 rows, which lack lines. The old matcher raised on them, so the scenario failed for a reason unrelated to its claim. A message that does not decode cannot carry this scenario's purchase_id.
Alternatives: give the Outcome 14 rows a dead-letter queue of their own (needs a rabbitmq/ change, out of scope).

## L-009 · observation · engineer · 2026-12-18T17:32Z
What: mix deps.get in apps/order reports postgrex 0.23.0 as retired for a security issue (SCRAM AuthenticationOk without the server signature when channel binding is required), and further security advisories on other locked packages.
Evidence: `cd apps/order && mix deps.get` prints "postgrex 0.23.0 RETIRED! VULNERABLE!", EEF-CVE-2026-151446 (HIGH), EEF-CVE-2026-139965 and an HPACK advisory, then "Found packages with security advisories". This task did not change those locks.

## L-010 · observation · engineer · 2026-12-18T17:32Z
What: The contract sets no maximum on a line's quantity, while order_skus.quantity is INTEGER (the plan's Schema). A purchase.submitted with a quantity above 2147483647 passes every check, then fails the write on each delivery, so it is requeued until the delivery limit dead-letters it. A check against the column's range, or a maximum in the contract, would dead-letter it at once.
Evidence: Postgrex raises DBConnection.EncodeError "expected an integer in -2147483648..2147483647, got 3000000000" for such a line (seen while writing apps/order/test/order/orders_test.exs).

## L-011 · observation · engineer · 2026-12-18T17:32Z
What: The comment in the step "order and product have handled every message published before" says order acks a purchase.submitted before it publishes its order.accepted. order acks only after the broker confirms the publish, since task 010.
Evidence: tests/system/features/steps/common.py:150-152; apps/order/lib/order/consumer.ex handle_message/3 returns the message, and so acks it, only after Order.Accepted.publish/3 returns :ok.

## L-012 · decision · engineer · 2026-12-18T20:14Z
Refs: plan#documentation
Where: docs/services/order.md:21
What: Leave the changes to docs/services/order.md that the Documentation section lists to the technical-writer stage, and keep this task's own changes to contracts/events.md and apps/order/README.md.
Why: The engineer does not write docs/, and the user reverted the earlier engineer's edit there (e0211fe). The plan says what the file must say, not which role writes it, and the pipeline runs the technical-writer after this stage.
Alternatives: edit docs/services/order.md again (outside the engineer's paths); raise a question (the plan does not conflict, so it is not a blocker).

## L-013 · none · technical-writer · 2026-12-18T20:15Z
Refs: plan#documentation, plan#decisions-made-while-planning-planner, L-012

## L-014 · ruling · reviewer · 2026-12-18T20:21Z
Refs: L-001
Verdict: accept

## L-015 · ruling · reviewer · 2026-12-18T20:21Z
Refs: L-002
Verdict: accept

## L-016 · ruling · reviewer · 2026-12-18T20:21Z
Refs: L-003
Verdict: accept

## L-017 · ruling · reviewer · 2026-12-18T20:21Z
Refs: L-004
Verdict: accept

## L-018 · ruling · reviewer · 2026-12-18T20:21Z
Refs: L-005
Verdict: accept

## L-019 · ruling · reviewer · 2026-12-18T20:21Z
Refs: L-006
Verdict: accept

## L-020 · ruling · reviewer · 2026-12-18T20:21Z
Refs: L-007
Verdict: accept

## L-021 · ruling · reviewer · 2026-12-18T20:21Z
Refs: L-008
Verdict: accept

## L-022 · ruling · reviewer · 2026-12-18T20:21Z
Refs: L-012
Verdict: accept

## L-023 · observation · reviewer · 2026-12-18T20:21Z
What: A purchase.submitted whose strings hold a NUL character passes every check of "Valid messages", then fails the write on each delivery, so it is requeued until the delivery limit dead-letters it, as L-010 reports for an oversize quantity. Postgres text refuses NUL. A check for NUL in each string, or a rule in the contract, would dead-letter it at once. The plan's checks allow it, so the code follows the plan here.
Evidence: apps/order/test/order/consumer_test.exs:337 uses exactly such a description ("a wrap\u0000set") to make the write fail, and the test asserts a requeue rather than a dead-letter.

## L-024 · none · engineer · 2026-12-18T20:29Z
Refs: plan#outcome-14, plan#valid-messages, I-001

## L-025 · none · technical-writer · 2026-12-18T20:29Z
Refs: L-002, L-004, L-013
