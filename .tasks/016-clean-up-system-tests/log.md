# Log

## L-001 · decision · engineer · 2026-12-10T18:52Z
Refs: plan#facts
Where: tests/system/features/steps/order.py:77
What: Outcome 7 starts with a step, "order has handled every Purchase submitted before", that publishes a purchase.submitted with a new purchase_id built from the events.md example, and reads its order.accepted off the scenario's test queue. Only then does the scenario check out on cart and count exactly.
Why: Facts say the exact count needs earlier messages to have finished before the checkout, and that a queue count of zero is not to be trusted. order handles one message at a time in queue order, so once the new Purchase's order.accepted arrive, every earlier one has already passed through the test queue. This step is setup, not a readiness wait, so the judged rule that a readiness wait publishes nothing does not apply to it.
Alternatives: poll the queue counts of order.purchase.submitted until they read zero, which Facts warn against; declare the test queue late and hope nothing is in flight.

## L-002 · decision · engineer · 2026-12-10T18:52Z
Refs: plan#facts, plan#outcome-15
Where: tests/system/features/checkout.feature:33
What: Which earlier tags each scenario keeps. Kept: 002-1, 002-3 and 005-11 on Outcome 1; 005-12 and 005-13 on the Outcome 2 examples; 007-8, 007-9 and 007-10 on Outcome 5; 007-13, 007-14 and 007-15 on Outcome 6; 010-2 to 010-6 and 010-15 on Outcome 7; 010-16 and 011-6 on Outcome 10; 007-16, 010-17 and 011-7 on Outcome 11; 008-8 on Outcome 12; 011-9 on Outcome 13; 010-19 and 011-10 on each scenario that checks order's or product's log for its broker password. Dropped: 007-18 (it also claims the create's and add's fixed bodies), 007-1, 007-2 and 007-11 (a fixed purchase_id, queue counts, and the nack path), 007-12 (it claims /healthz reports healthy, which the scenario no longer reads), 010-13 and 011-4 (both claim a warning log line), 010-14 (dead-lettering at the limit does not tell a requeue from a reject), 008-7 (the healthcheck command).
Why: Facts keep a tag only where the scenario still proves its Outcome line in full. 010-19 and 011-10 are universal claims about the log; the earlier suite tagged them on each scenario that checked a case, and these scenarios keep that practice.
Alternatives: drop 010-19 and 011-10 everywhere, since no one scenario proves a universal claim in full.

## L-003 · decision · engineer · 2026-12-10T18:52Z
Refs: plan#facts
Where: tests/system/support/broker.py:122
What: A scenario reads a dead-letter queue with basic.get and acks nothing. Every message it takes, its own included, goes back to the queue when the scenario's connection closes.
Why: Facts let a scenario read a dead-letter queue directly and find its own message by a marker. Acking would take other scenarios' messages, and an operator's evidence, off a shared queue (rule 12). Each return counts as a delivery on a quorum queue, but a run reads each dead-letter queue a handful of times, far below the limit of 20.
Alternatives: take with auto-ack, which empties the queue of everything read; nack with requeue each message that is not the scenario's, which counts a delivery at once.

## L-004 · decision · engineer · 2026-12-10T18:52Z
Refs: plan#outcome-9
Where: tests/system/features/steps/order.py:172
What: Outcome 9 also asserts that the x-death reason on the dead-lettered purchase.submitted is delivery_limit.
Why: A reject without requeue would also put the message in the dead-letter queue. The reason shows it got there because the broker kept refusing the order.accepted, which is the claim.
Alternatives: assert arrival only, which a reject would also satisfy.

## L-005 · decision · engineer · 2026-12-10T18:52Z
Refs: plan#waits
Where: tests/system/features/steps/common.py:62
What: A wait that covers a container's start uses START_TIMEOUT: the wait for a container of the scenario's own to answer HTTP, for its log to report it cannot connect to the broker, for its consumer on product.order.accepted, for the scenario's Postgres to accept connections again, and for the run's product to resolve SKUs, since product may still be migrating when the run starts. Every other wait uses EVENT_TIMEOUT, including order's health after its Postgres is back. The run's services' first readiness (cart's connection to the broker) uses EVENT_TIMEOUT, since run.sh waits for them to start.
Why: Facts give two waits, one for a container to start and one for something that has started, and these waits each include a start or follow one.
Alternatives: EVENT_TIMEOUT for the log and consumer waits, which would race a slow container start.

## L-006 · decision · engineer · 2026-12-10T18:52Z
Refs: plan#facts
Where: tests/system/support/settings.py:39
What: settings.py holds the token product accepts from cart, as CART_TOKEN, beside the other values compose.yaml gives the stack, and support/config.py, which resolved compose.yaml to read it, goes.
Why: Rule 15 puts service addresses in settings.py, which already held the dev token, the DSNs and the broker passwords from compose.yaml. Resolving the whole Compose configuration was only needed by the configuration checks the plan removes.
Alternatives: keep config.py's resolution for this one value.

## L-007 · decision · engineer · 2026-12-10T18:52Z
Refs: plan#rule-12
Where: tests/system/support/services.py:175
What: Before Outcome 11 closes a run service's connections, it registers a cleanup that waits for the service to hold its connections again, and restarts it with Compose when it does not.
Why: Rule 12 asks for a cleanup registered first whenever a step changes something other scenarios share. A closed connection cannot be reopened from outside, so the cleanup restores a service that failed to reconnect.
Alternatives: no cleanup, since a passing scenario already proves the reconnect.

## L-008 · decision · engineer · 2026-12-10T18:52Z
Refs: plan#outcome-4
Where: tests/system/support/watch.py:130
What: Outcome 4 takes the purchase.submitted off the queue at once, then counts it through watch.StartingWith, which gives the message already taken and then reads the queue, so expect_one keeps reading for the settle window.
Why: Rule 6 asks for expect_one or expect_exactly for "exactly one", and Outcome 4 also needs the message to be in the queue at once.
Alternatives: expect_exactly with a count of 0 after the take, whose failure would read oddly.

## L-009 · decision · engineer · 2026-12-10T18:52Z
Refs: plan#outcome-13
Where: tests/system/features/steps/product.py:79
What: Outcome 13 publishes 6 order.accepted just before the signal, as the 011 scenario did, and leaves the count out of the feature file.
Why: The Outcome says "every order.accepted published just before the signal" and names no count; rule 14 keeps values out of the feature file.
Alternatives: name the count in the feature file.

## L-010 · none · technical-writer · 2026-12-10T18:54Z
Refs: plan#outcome-17, plan#outcome-18, L-006

## L-011 · ruling · reviewer · 2026-12-10T19:00Z
Refs: L-001
Verdict: accept

## L-012 · ruling · reviewer · 2026-12-10T19:00Z
Refs: L-002
Verdict: accept

## L-013 · ruling · reviewer · 2026-12-10T19:00Z
Refs: L-003
Verdict: accept

## L-014 · ruling · reviewer · 2026-12-10T19:00Z
Refs: L-004
Verdict: accept

## L-015 · ruling · reviewer · 2026-12-10T19:00Z
Refs: L-005
Verdict: accept

## L-016 · ruling · reviewer · 2026-12-10T19:00Z
Refs: L-006
Verdict: accept

## L-017 · ruling · reviewer · 2026-12-10T19:00Z
Refs: L-007
Verdict: accept

## L-018 · ruling · reviewer · 2026-12-10T19:00Z
Refs: L-008
Verdict: accept

## L-019 · ruling · reviewer · 2026-12-10T19:00Z
Refs: L-009
Verdict: accept
