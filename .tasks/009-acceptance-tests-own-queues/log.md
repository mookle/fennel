# Log

## L-001 · decision · engineer · 2026-12-07T18:00Z
Refs: plan#outcome-3, plan#facts
Where: tests/acceptance/006-compose-rabbitmq.test.sh:103
What: Declare each test queue durable (classic, with x-expires 300000), not non-durable.
Why: The broker refuses a non-durable, non-exclusive queue: PUT gave 400 "Feature `transient_nonexcl_queues` is deprecated. By default, this feature is not permitted anymore." The management API cannot declare an exclusive queue, and enabling the feature means editing rabbitmq.conf, which is out of scope. The Facts line says a non-durable queue "is enough", not that one is required; x-expires still removes a durable queue.
Alternatives: permit transient_nonexcl_queues in rabbitmq/rabbitmq.conf (out of scope); declare over AMQP from a container as an exclusive queue (needs a client and a held connection).

## L-002 · decision · engineer · 2026-12-07T18:04Z
Refs: plan#outcome-5, plan#outcome-6
Where: tests/acceptance/006-compose-rabbitmq.test.sh:238
What: For 006 Outcomes 7 and 8, the test looks for its own message by its marker: the test queue bound with the key holds it exactly once, and the test queue bound with the other key does not hold it. It does not require either test queue to hold nothing else.
Why: A test queue sees everything any publisher routes to fennel.events with its key while it exists. Once task 010 lands, order publishes order.accepted for leftover purchase.submitted messages at any time, so "holds only the marker" or "holds nothing" would race. The marker still proves where the test's own message went.
Alternatives: require exact contents, as the old check did on the service queues.

## L-003 · decision · engineer · 2026-12-07T18:04Z
Refs: plan#outcome-1, plan#outcome-8
Where: tests/acceptance/007-cart-publishes-on-checkout.test.sh:690
What: 007 Outcome 18 reads the same test queue, bound with purchase.submitted, which every earlier check has emptied, and requires it to hold nothing after create and add. Outcome 2 takes from the test queue once, straight after the 202, and requires exactly one message.
Why: Line 1 forbids taking from order.purchase.submitted, which Outcome 18 did, and line 8 does not name Outcome 18. A purchase.submitted binding checks exactly what the old check did. A "#" binding would be wider, but would race with order.accepted messages order publishes after task 010. For Outcome 2, cart returns 202 only after the broker confirms, and the broker confirms once the message is in every queue it routes to, so one take sees every message the checkout published.
Alternatives: bind a separate Outcome 18 queue with "#"; poll the test queue for a while after the 202 for a late duplicate.

## L-004 · decision · engineer · 2026-12-07T18:04Z
Refs: plan#outcome-4, plan#outcome-7
Where: tests/acceptance/006-compose-rabbitmq.test.sh:44
What: The EXIT trap of 006 and 007 deletes the run's test queues, then lists the broker's queues and fails the test, with a FAIL line, if one whose name starts with the run's prefix remains. 006 Outcome 13 calls the same function. The echo of each Outcome line keeps the text of the 006 or 007 plan, and a comment beside the check says how it now proves it.
Why: Line 4 holds on every exit, so the test proves it on every exit rather than only on a pass. README requires the test to print the line it covers, and the 006 and 007 plans are not edited.
Alternatives: delete without checking; print the restated line from this plan instead of the original.

## L-005 · observation · engineer · 2026-12-07T18:04Z
What: The 006 test publishes plain-string payloads ("acceptance-006-<pid>-<ns>-<key>") to fennel.events with routing keys purchase.submitted and order.accepted, so they reach order.purchase.submitted and product.order.accepted through the real bindings. Once tasks 010 and 011 attach consumers, order and product will get these non-envelope messages. Their consumers need to reject a malformed message (ack or dead-letter it, not requeue it in a loop, and not crash).
Evidence: tests/acceptance/006-compose-rabbitmq.test.sh Outcomes 7 and 8; the manual consumer for line 11 logged "got order.accepted b'acceptance-006-378651-1796666451145560619-order.accepted'".

## L-006 · decision · engineer · 2026-12-07T18:09Z
Refs: plan#outcome-3, plan#outcome-9, plan#outcome-10, plan#outcome-11
Where: tests/acceptance/007-cart-publishes-on-checkout.test.sh:120
What: Proved lines 3, 9, 10 and 11 by hand against this tree's stack.
Why: Line 10: 002, 006 and 007 each exited 0 with no consumer. Line 9: after those runs order.purchase.submitted held 4 messages and product.order.accepted 1 (rabbitmqctl list_queues), and 006 and 007 then exited 0 again. Line 11: a throwaway container (python:3-slim with pika, name 009-acceptance-tests-own-queues-manual-consumer, network 009-acceptance-tests-own-queues_default, user dev) consumed both service queues and acked every message; with it attached (1 consumer on each), 002, 006 and 007 each exited 0, and both queues stayed at 0 messages. Line 3: a 007 run killed with SIGKILL after its setup left test.007-420426-1796666611408183953.submitted with arguments {x-expires: 300000, x-queue-type: classic}; it was still listed at 18:08:06 and gone at 18:09:23, about 5 minutes after the kill at 18:03:35.
Alternatives: none.

## L-007 · decision · technical-writer · 2026-12-07T18:11Z
Refs: plan#outcome-1, L-005
Where: tests/acceptance/README.md
What: Document the test queue convention in tests/acceptance/README.md only, with no ADR. Add to the engineer's rule that a test may read a service queue's declaration and bindings, that its published messages stay in the service queues, and what the copied helpers depend on. Reword "once that service runs" to "once a consumer is attached".
Why: The convention is local to the acceptance tests, which are a stand-in suite, and changes no service or topology, so it is below the bar in docs/decisions/README.md. No service consumes a queue yet, and order already runs, so the old wording was wrong.
Alternatives: an ADR for test queues; leave the engineer's paragraph as it was.

## L-008 · ruling · reviewer · 2026-12-07T18:15Z
Refs: L-001
Verdict: accept

## L-009 · ruling · reviewer · 2026-12-07T18:15Z
Refs: L-002
Verdict: accept

## L-010 · ruling · reviewer · 2026-12-07T18:15Z
Refs: L-003
Verdict: accept

## L-011 · ruling · reviewer · 2026-12-07T18:15Z
Refs: L-004
Verdict: accept

## L-012 · ruling · reviewer · 2026-12-07T18:15Z
Refs: L-006
Verdict: accept

## L-013 · ruling · reviewer · 2026-12-07T18:15Z
Refs: L-007
Verdict: accept
