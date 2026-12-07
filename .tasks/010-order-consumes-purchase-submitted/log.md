# Log

## L-001 · decision · engineer · 2026-12-07T18:59Z
Refs: plan#judged-criteria, plan#outcome-16, plan#outcome-19
Where: apps/order/lib/order/consumer/client.ex:1
What: The broadway_rabbitmq producer connects through Order.Consumer.Client, passed via the producer's `:client` option, which broadway_rabbitmq 0.8 accepts but does not document. It wraps BroadwayRabbitMQ.AmqpClient and (1) keeps the URL out of the producer's options and state (the pipeline passes `connection: []` and a `:url` function; the URL is put in place only for the connect call), (2) logs the first failed attempt in a run at warning level, redacted, and a `:logger` primary filter installed in Order.Application drops the producer's own per-attempt error line, (3) hands the producer `:econnrefused` for every failure after logging the real reason, because the producer raises on any reason outside a short list (e.g. `:timeout`, `:ehostunreach`) and would crash-loop the pipeline. The producer's own once-per-loss warning ("AMQP channel/connection went down") is kept for a lost connection.
Why: The judged criterion asks for one line per run of failures even though broadway_rabbitmq logs every attempt, and line 19 asks for no password in any log line; the producer holds its options in GenStage state, which a crash report prints at debug level. The documented hooks cannot do either: `merge_options` puts the URL back into state, and `{:custom_pool, ...}` returns errors the producer always crashes on.
Alternatives: only filter the producer's log lines and accept the URL in state; write a custom Broadway producer instead of broadway_rabbitmq (contradicts the Facts).

## L-002 · decision · engineer · 2026-12-07T18:59Z
Refs: plan#outcome-14, plan#outcome-11
Where: apps/order/lib/order/publisher.ex:150
What: Order.Publisher, unlike cart's broker, holds a publish request that arrives while it has no connection for up to 5 seconds, publishes it once a connection opens, and fails it with :not_connected (so the consumer requeues) only after that wait. The confirm wait is a further 5 seconds; the caller waits 11 seconds in all. Both order.accepted messages are published on one confirm-mode channel and confirmed by one wait_for_confirms.
Why: The consumer and the publisher connect independently. Failing at once would requeue each message straight back, and a backlog delivered before the publisher connects (at start, or after a reconnect) would reach the delivery limit of 20 within milliseconds and be dead-lettered. The wait throttles that to one attempt per 5 seconds.
Alternatives: fail at once, as cart does (loses the backlog to the dead-letter queue); delay the consumer's start until the publisher connects (does not cover a later reconnect).

## L-003 · decision · engineer · 2026-12-07T18:59Z
Refs: plan#outcome-1, plan#outcome-11
Where: apps/order/lib/order/consumer.ex:47
What: The pipeline runs one producer, one processor with max_demand 1, qos prefetch_count 10, and a reconnect backoff that grows at random from 1 to 5 seconds (rand_exp). The info line for a consumed message reads "consumed id=<id> type=purchase.submitted purchase_id=<id>"; the warning for an invalid message gives the reason and the first 200 bytes of the body.
Why: Order.Publisher handles one request at a time, so more processors only wait; max_demand 1 acks each message as soon as its own confirm comes. The backoff default reaches 30 seconds, which would make a reconnect after a long outage slow. The body excerpt lets an operator find the dead-lettered message; the cap keeps a large body out of the log.
Alternatives: Broadway's defaults (processor concurrency of 2x schedulers, max_demand 10, backoff to 30 s); log the whole body or none of it.

## L-004 · decision · engineer · 2026-12-07T18:59Z
Refs: plan#outcome-7, plan#facts
Where: apps/order/mix.exs:30
What: Besides broadway and broadway_rabbitmq (named in the Facts), mix.exs declares amqp ~> 4.3, which broadway_rabbitmq already pulls in, because Order.Publisher calls it directly; and jsv ~> 0.28.2 as a test-only dependency for the line 7 schema check, as cart does.
Why: Line 7 and the judged criterion require validating against the schema extracted from contracts/events.md at test time, which needs a JSON Schema validator; jsv is the one cart already uses. Calling a transitive dependency without declaring it would break if broadway_rabbitmq dropped it.
Alternatives: hand-check the schema's fields (does not validate against the contract); leave amqp transitive.

## L-005 · decision · engineer · 2026-12-07T18:59Z
Refs: plan#outcome-18
Where: tests/acceptance/008-order-project.test.sh:12
What: The 008 acceptance test now passes FENNEL_ORDER_AMQP_URL=amqp://order:order-password@127.0.0.1:1 to every order container it runs.
Why: The release now refuses to start without the variable, so 008's own containers would exit before its checks ran. A URL at which nothing listens lets them start and serve without consuming from the broker during 008. Task 007 made the same change to 005 for cart (007 log L-006).
Alternatives: point them at rabbitmq (they would consume the queue during 008).

## L-006 · decision · engineer · 2026-12-07T18:59Z
Refs: plan#outcome-1, plan#outcome-16, plan#outcome-17, plan#outcome-13
Where: tests/acceptance/order-consumes-purchase-submitted.test.sh:1
What: In the acceptance test, line 1 counts the consumers on the queue that /api/consumers lists for channels from the Compose order container's address. Line 16 points the container at order-db:5672, and also checks that each side logged its failure once over about 12 seconds of attempts. Line 17 publishes six valid messages after both reconnects and checks the ones the test container logged, since it and the Compose order share the queue round robin. Line 13 publishes a non-JSON body and a JSON envelope of another type with a run-unique purchase_id, and checks no order.accepted carries that id once the message is dead-lettered. test_queue takes an optional third argument, the exchange to bind to, so one helper declares both the order.accepted and the dead-letter test queue.
Why: Line 1 must not count the containers lines 16 and 17 start. Stopping the Compose order is out of scope, so line 17 cannot make the test container the only consumer. order publishes before it rejects, so a dead-lettered message proves any publish for it has already reached the test queue.
Alternatives: count all consumers on the queue (counts the test's own containers); publish one message in line 17 (passes or fails on which consumer the broker picks).

## L-007 · question · engineer · 2026-12-07T18:59Z
Question: Once order publishes order.accepted, tests/acceptance/broker-dead-letter-queues.test.sh (task 012) fails at setup on every full run, because product.order.accepted holds messages nothing consumes until task 011; may this task change that test, against the plan's Fact that the build-up "does no harm"?
Options: (a) revise the plan so this task changes broker-dead-letter-queues.test.sh to skip Outcome 10 for a service queue that holds messages the test did not publish, printing why, as it already skips a queue with a consumer; task 011's consumer then makes it skip by the consumer rule anyway. (b) land task 011 first, so product.order.accepted has a consumer and the 012 test skips it by the existing rule, and leave this task's branch unmerged until then. (c) let the 012 test purge product.order.accepted before its check (relaxes the README rule that a test never purges a service queue).
Recommendation: (a): it keeps the suite green now, matches the test's existing skip for a consumed queue, and loses nothing once 011 lands, since the check skips that queue from then on regardless.
Evidence: bash tests/acceptance/broker-dead-letter-queues.test.sh exits 1 with "FAIL: setup: product.order.accepted holds 22 messages, want 0; the test does not purge it, nor reject a message it did not publish" (tests/acceptance/broker-dead-letter-queues.test.sh:305-308). In scripts/check.sh's run, 007 leaves a purchase.submitted in order.purchase.submitted, 008 starts the Compose order, which consumes it and publishes two order.accepted to product.order.accepted, and broker-dead-letter-queues runs after them alphabetically. plan.md Facts: "Until task 011 lands, nothing consumes product.order.accepted, so the messages order publishes build up there. The acceptance test reads them only through its own test queue, so this does no harm." Every other check passes: apps/order mix test 69/69; 007, 008, each-tree-runs-its-own-stack and order-consumes-purchase-submitted acceptance tests exit 0.

## L-008 · decision · technical-writer · 2026-12-07T20:57Z
Refs: L-001, L-002, L-003, plan#judged-criteria
Where: apps/order/README.md
What: No new ADR, and no change to docs/services/order.md. The stage's documentation is apps/order/README.md, where I corrected that the timestamps are not fixed, added FENNEL_ORDER_AMQP_URL to the steps for running without Docker, and added the delivery limit, the warning lines and the acceptance test.
Why: L-001 to L-003 are local to order's connection handling and pipeline settings, which the ADR index's bar leaves out, and the module docs explain them. docs/services/order.md describes the design, which this fixed stage does not change.
Alternatives: an ADR for the publisher's 5-second wait for a connection (L-002); a section on the current fixed stage in docs/services/order.md, which would restate the README.

## L-009 · observation · technical-writer · 2026-12-07T20:57Z
What: scripts/check.sh does not yet unset FENNEL_ORDER_AMQP_URL for apps/order's mix test. The plan's Facts say the user adds `-u FENNEL_ORDER_AMQP_URL` there.
Evidence: the `step env -u FENNEL_ORDER_DSN -u FENNEL_ORDER_PORT` line in scripts/check.sh

## L-010 · ruling · reviewer · 2026-12-07T21:01Z
Refs: L-001
Verdict: accept

## L-011 · ruling · reviewer · 2026-12-07T21:01Z
Refs: L-002
Verdict: accept

## L-012 · ruling · reviewer · 2026-12-07T21:01Z
Refs: L-003
Verdict: accept

## L-013 · ruling · reviewer · 2026-12-07T21:01Z
Refs: L-004
Verdict: accept

## L-014 · ruling · reviewer · 2026-12-07T21:01Z
Refs: L-005
Verdict: accept

## L-015 · ruling · reviewer · 2026-12-07T21:01Z
Refs: L-006
Verdict: accept

## L-016 · ruling · reviewer · 2026-12-07T21:01Z
Refs: L-008
Verdict: accept

## L-017 · decision · engineer · 2026-12-07T21:14Z
Refs: r002, plan#outcome-18
Where: apps/order/config/runtime.exs:3
What: To make r002's README sentence ("refuses to start if any of the above variables are unset or empty, and its error names the variable") true of FENNEL_ORDER_PORT, the release now raises an error naming FENNEL_ORDER_PORT when it is set but empty, only whitespace, not an integer, or outside 1 to 65535. Unset still means 4001, as the README's list says. Unit tests in apps/order/test/order/runtime_config_test.exs cover each case.
Why: Before, an empty or whitespace port already stopped the start, but with an ArgumentError from String.to_integer that did not name the variable, so the revised sentence was false for the port. Making the port required instead would contradict the README's "It defaults to 4001".
Alternatives: leave the code and ask the technical writer to narrow the sentence to the two required variables; make FENNEL_ORDER_PORT required.

## L-018 · observation · engineer · 2026-12-07T21:14Z
What: For the technical writer reviewing r002: apps/order/README.md:23 says the release refuses to start if any of the three variables is "unset", but FENNEL_ORDER_PORT unset falls back to 4001 (README line 19, apps/order/config/runtime.exs). The code now refuses an empty, whitespace or non-numeric port with an error naming it, so only the "unset" half of the sentence is loose for the port.
Evidence: apps/order/config/runtime.exs:3-20; apps/order/README.md:19,23

## L-019 · decision · technical-writer · 2026-12-07T21:14Z
Refs: r002, I-001, L-017, L-018
Where: apps/order/README.md:23
What: Reworded the sentence that r002 revised. It now says the release refuses to start if FENNEL_ORDER_DSN or FENNEL_ORDER_AMQP_URL is unset, if any of the three variables is empty, or if FENNEL_ORDER_PORT is not a port number from 1 to 65535.
Why: r002 asks the sentence to cover all three variables and asks for a review of the wording. As written it was false for an unset FENNEL_ORDER_PORT, which falls back to 4001 (L-018), and it left out the port check that L-017 added.
Alternatives: keep the sentence and add an exception for an unset port; make the code require the port, which contradicts the documented default.

## L-020 · ruling · reviewer · 2026-12-07T21:17Z
Refs: L-017
Verdict: accept

## L-021 · ruling · reviewer · 2026-12-07T21:17Z
Refs: L-019
Verdict: accept
