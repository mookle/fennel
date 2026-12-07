# Log

## L-001 · decision · engineer · 2026-12-07T18:46Z
Refs: plan#outcome-8
Where: apps/product/cmd/product/config.go:74
What: loadConfig trims whitespace from FENNEL_PRODUCT_AMQP_URL and keeps the trimmed value, and it also refuses a value that amqp091-go cannot parse as an AMQP URL, with an error that names the variable and never its value.
Why: Line 8 refuses only unset, empty or blank. A malformed URL can never connect, so failing at start is clearer than one "cannot connect" warning; the error leaves out the parser's text because url.Parse errors can quote the URL with its password (line 10).
Alternatives: accept any non-blank value and let the background connect log the parse failure, the literal reading.

## L-002 · decision · engineer · 2026-12-07T18:46Z
Refs: plan#outcome-2, plan#outcome-4
Where: apps/product/internal/consumer/handle.go:83
What: A valid message does not need an envelope id. event_id logs the id as its string when it is one, as its JSON text when it is another value, and empty when absent. Any string counts for order_id and purchase_id, the empty string included; a JSON null counts as absent.
Why: The plan defines a valid message by type, data.order_id and data.purchase_id only, so rejecting a message for its id would extend the definition.
Alternatives: require a string id, which would dead-letter messages the plan calls valid.

## L-003 · decision · engineer · 2026-12-07T18:46Z
Refs: plan#outcome-4
Where: apps/product/internal/consumer/handle.go:22
What: The warning for an invalid message carries reason, message_id and routing_key, and not the body. A failed ack or reject is logged as a second warning.
Why: The plan names no fields for the warning. message_id lets the acceptance test find the one line for the message it published; the body may be large or hold anything. A failed ack means the broker redelivers, which an operator should see.
Alternatives: log the body, truncated.

## L-004 · decision · engineer · 2026-12-07T18:46Z
Refs: plan#outcome-7, plan#outcome-9
Where: apps/product/internal/consumer/consumer.go:33
What: Reconnect interval 2 s (as cart), dial and handshake bounded at 5 s and cancelled by the shutdown signal, connection close bounded at 2 s. A failure to open the channel or start consuming counts as a failed connection attempt. On shutdown the consumer closes the connection without a basic.cancel, so the broker requeues any delivery buffered but not yet handled.
Why: The plan fixes no timings; these keep a stop within the 8-second budget even mid-handshake. Closing the connection is enough to stop deliveries and requeue unacked ones.
Alternatives: amqp091-go's DefaultDial with its 30 s timeout, which could outlast the shutdown budget.

## L-005 · observation · engineer · 2026-12-07T18:52Z
What: scripts/check.sh fails in tests/acceptance/broker-dead-letter-queues.test.sh (task 012), whose Outcome 10 requires order.purchase.submitted to hold 0 messages while no consumer is attached. 007-cart-publishes-on-checkout.test.sh runs before it and leaves its purchase.submitted messages in that queue (as task 009 intends), and nothing consumes the queue until task 010 lands, so the 012 test fails on any stack where 007 has run.
Evidence: check.sh output "FAIL: setup: order.purchase.submitted holds 7 messages, want 0; the test does not purge it, nor reject a message it did not publish". The product.order.accepted half now takes the skip path, because product holds a consumer. This task changes neither test nor the order queue.

## L-006 · decision · technical-writer · 2026-12-07T18:53Z
Refs: plan#outcome-2, plan#outcome-4, L-002
Where: apps/product/README.md
What: No ADR, and no change to docs/services/product.md or docs/ARCHITECTURE.md. The only doc change is apps/product/README.md: its consumer section moves below the dev caller example, states what a valid message is and how to start the broker, and no longer says that order publishes the events.
Why: The choices in L-001 to L-004 are local to product, and ADR-0034 and ADR-0036 already cover the topology and the rejects. The design docs describe the target consumer with its decrement and dedupe, and the README states what is built so far, so a second statement of that would drift. The section had split the dev caller example from the configuration list, and nothing on this branch makes order publish.
Alternatives: add a "logs only for now" note to the Event consumption section of docs/services/product.md.

## L-007 · ruling · reviewer · 2026-12-07T18:57Z
Refs: L-001
Verdict: accept

## L-008 · ruling · reviewer · 2026-12-07T18:57Z
Refs: L-002
Verdict: accept

## L-009 · ruling · reviewer · 2026-12-07T18:57Z
Refs: L-003
Verdict: accept

## L-010 · ruling · reviewer · 2026-12-07T18:57Z
Refs: L-004
Verdict: accept

## L-011 · ruling · reviewer · 2026-12-07T18:57Z
Refs: L-006
Verdict: accept

## L-012 · question · reviewer · 2026-12-07T18:57Z
Refs: L-005
Question: scripts/check.sh fails on this branch and on main, in tests/acceptance/broker-dead-letter-queues.test.sh Outcome 10, and the review hook refuses a pass while it fails. Fixing it is outside this plan. How should this task proceed?
Options: (a) land task 010 first, so order consumes order.purchase.submitted and the queue drains; (b) fix main in a separate task (the 012 test's setup precondition conflicts with 007 leaving its messages, #18 merged before #17), then rebase this branch; (c) revise this plan to allow a change to broker-dead-letter-queues.test.sh.
Recommendation: (b), a separate fix on main; the fault is a conflict between two merged tests, and this task's own acceptance test and unit tests pass.
Evidence: run-checks.sh output "FAIL: setup: order.purchase.submitted holds 14 messages, want 0; the test does not purge it, nor reject a message it did not publish" then "FAIL broker-dead-letter-queues.test.sh", 10 passed 1 failed. git diff main...HEAD --stat -- tests/ lists only product-consumes-order-accepted.test.sh, which passes. L-005 records the same cause.

## L-013 · none · technical-writer · 2026-12-07T21:32Z
Refs: plan#revisions, L-006
