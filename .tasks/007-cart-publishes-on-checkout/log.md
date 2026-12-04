# Log

## L-001 · decision · engineer · 2026-12-01T16:40Z
Refs: plan#outcome-11, plan#outcome-16, plan#judged-criteria
Where: apps/cart/lib/cart/broker.ex:1
What: Cart.Broker is a GenServer under Cart.Supervisor that opens the connection in a separate monitored process, so a slow connect never blocks checkout. Publishes go through the GenServer one at a time; the caller waits 6 seconds (the 5-second confirm bound plus 1 second) and gets {:error, :timeout} past that. The AMQP calls sit behind a Cart.Broker.Client behaviour, with Cart.Broker.AMQPClient for RabbitMQ and Cart.FakeBroker (test/support) standing in for the broker in mix test. The reconnect interval is 2 seconds, the AMQP connection timeout 5 seconds, and the connection is named "cart". A channel error also drops and reopens the connection.
Why: The plan requires a background connect, a 502 at once with no connection, and unit tests that stand in for the broker; nack and timeout cannot be produced from the running broker. The interval and timeouts are unspecified.
Alternatives: connect inside the GenServer (blocks publishes during a slow connect); publish from the caller's process on a shared channel (confirms of concurrent publishes intermix); Req.Test-style ownership stubs.

## L-002 · decision · engineer · 2026-12-01T16:40Z
Refs: plan#judged-criteria
Where: apps/cart/lib/cart/broker.ex:215
What: Log each failed publish and each lost connection once at warning, and log only the first failed connection attempt in a run of failures (not every 2-second retry). A successful connect logs at info. Every log line replaces the password (decoded and URL-encoded forms) with [redacted]; the URL is read from app config in init rather than passed in the child spec, and format_status/1 hides it, so crash reports cannot print it.
Why: The criterion says each failed publish and each lost connection is logged once and no line holds the password; it does not settle repeated connect failures, and logging every retry would flood the log while the broker is down.
Alternatives: log every failed attempt; log no connect failures at all.

## L-003 · decision · engineer · 2026-12-01T16:40Z
Refs: plan#facts
Where: apps/cart/lib/cart/checkout.ex:17
What: Fixed values: envelope id 019e8a3c-8a61-7c3d-9e47-5b2f0a1c6d98, user_id "user_1", delivery_address {name "Ada Lovelace", line1 "12 Fennel Street", city "London", postcode "N1 9GU", country_id "GB"}, quantities 1 (shop_42 line) and 2 (shop_7 line). occurred_at keeps microseconds (DateTime.to_iso8601 of utc_now). The fixed purchase id moved from Cart.Router to Cart.Checkout; Cart.Router.purchase_id/0 delegates to it, so it stays the definition the plan names. Cart.Event holds the envelope struct; Cart.Checkout builds the fixed data and calls Cart.Broker.
Why: The plan leaves user_id, address, quantities and the envelope id to the engineer. Second-precision occurred_at could fall before the request start (Outcome 5). Keeping the payload in Cart.Checkout leaves the router's HTTP handling unchanged when item 22 replaces it.
Alternatives: truncate occurred_at to seconds; keep the purchase id in the router and pass it in.

## L-004 · decision · engineer · 2026-12-01T16:40Z
Refs: plan#outcome-11, plan#outcome-3
Where: apps/cart/lib/cart/broker/amqp_client.ex:41
What: Publish without the mandatory flag, so a message the exchange cannot route is still acked and checkout returns 202. After a confirm timeout the channel is kept, not reopened.
Why: Outcome 11 keys success on the confirm only; handling basic.return needs a return handler and correlation that the plan does not ask for. A late nack after a timeout can only make the next checkout 502, the safe side.
Alternatives: mandatory publish with a return handler treated as a failure; reopen the channel after each timeout.

## L-005 · decision · engineer · 2026-12-01T16:40Z
Refs: plan#outcome-17
Where: apps/cart/lib/cart/broker.ex:102
What: When no :amqp_url is configured (the dev env, where runtime.exs reads no variables), Cart.Broker logs one warning, never connects, and checkout returns 502. The README says so.
Why: The release requires the variable, but `mix run` in dev reads none; crashing there would break the documented dev start, which already tolerates a missing product URL.
Alternatives: fetch_env! and fail to start in dev; a dev default URL (unreachable anyway, since 5672 is not published).

## L-006 · decision · engineer · 2026-12-01T16:40Z
Refs: plan#outcome-1, plan#outcome-17, plan#outcome-18
Where: tests/acceptance/002-cart-facade-api.test.sh:55
What: Changed two earlier acceptance tests. 005 passes FENNEL_CART_AMQP_URL to the containers it runs, since the release now refuses to start without it. 002 now starts rabbitmq, fails at setup when order.purchase.submitted is not empty, waits for a checkout to return 202, and takes back every message its checkouts publish. The checkout tests in apps/cart/test/cart/router_test.exs moved to the new checkout_test.exs, which runs against Cart.FakeBroker.
Why: Without these, 005 could not start its containers and 002's checkouts would either 502 (no broker) or leave messages that make 006 and 007 fail at setup.
Alternatives: leave 002 and 005 failing; purge the queue (out of scope).

## L-007 · decision · engineer · 2026-12-01T16:40Z
Refs: plan#outcome-2, plan#outcome-11
Where: tests/acceptance/007-cart-publishes-on-checkout.test.sh:95
What: The acceptance test proves "exactly one more message" by waiting up to 20 seconds for rabbitmqctl's count to reach before+1, then taking the messages through the management API and asserting exactly one came back. "No message" checks (line 18) take from the queue and assert an empty result. It also fails at setup when the queue has a consumer. Line 6 (schema validation) is proved in the unit test only; the host has no JSON Schema library, and the acceptance test checks the same message's fields for lines 7 to 10.
Why: The count of a quorum queue trails the queue by several seconds (it read 0 straight after a confirmed publish), so a single count read is wrong; taking is exact.
Alternatives: sleep a fixed time before counting; peek with requeue (raises the delivery count of other messages).

## L-008 · observation · engineer · 2026-12-01T16:40Z
What: scripts/check.sh in this worktree carries an uncommitted block that runs mix in apps/order, which does not exist on this branch, so check.sh fails here at that step. I did not write it and left it out of the commit.
Evidence: `git diff scripts/check.sh` at task start shows the added `cd apps/order` block; `ls apps` has no order.

## L-009 · observation · engineer · 2026-12-01T16:40Z
What: rabbitmqctl list_queues reports a stale message count for quorum queues for a few seconds after a publish or a get; 006-compose-rabbitmq.test.sh reads it once at setup and teardown, which can misreport right after another test touched the queue.
Evidence: In a first run of 007's acceptance test, the count read 0 straight after a confirmed checkout, while the management API get returned the message.

## L-010 · observation · engineer · 2026-12-01T16:40Z
What: All worktrees share one Compose project (fennel) and one fennel-cart image tag, so acceptance tests in parallel tasks rebuild and recreate each other's containers. Task 008's order service was running in the shared stack during this task.
Evidence: `docker compose ps` showed fennel-order-1 while working in the 007 worktree.

## L-011 · observation · engineer · 2026-12-01T16:40Z
What: mix deps.get reports a security advisory for plug 1.20.3 (EEF-CVE-2026-120287, multipart length limit), which this task did not change.
Evidence: `mix deps.get` output in apps/cart.

## L-012 · none · engineer · 2026-12-01T17:16Z
Refs: plan#r001

## L-013 · decision · technical-writer · 2026-12-01T17:17Z
Refs: plan#judged-criteria, plan#outcome-11, L-001, L-004
Where: apps/cart/README.md:52
What: The cart README now also states behaviour the engineer's text left out: publishes go one at a time with a 6-second caller bound, a 502 does not prove the message missed the queue, the channel is kept after a confirm timeout, there is no mandatory flag so an unroutable message still gets 202, and one queued publish can log two warnings. I also corrected the reconnect wording to cover failed attempts. docs/services/cart.md, docs/ARCHITECTURE.md and the root README are unchanged.
Why: An operator or the author of roadmap item 22 could otherwise read 502 as "not delivered" and 202 as "queued". The facade does not make the service design wrong, which already gates success on the publisher confirm.
Alternatives: leave these to the log and code comments; add failure handling to docs/services/cart.md, which would settle what happens to a persisted Purchase after a failed publish, and nothing records that.

## L-014 · decision · technical-writer · 2026-12-01T17:17Z
Refs: L-001, L-004, L-005
Where: docs/decisions/README.md:1
What: No new ADR for the publisher: the single GenServer and channel, background connect, no retry, no mandatory flag, or the 502.
Why: They are local to cart and can be changed without touching another service. ADR-0006 already makes RabbitMQ the broker, and contracts/events.md already gates checkout's success on the publisher confirm. Retry and an outbox are out of this task's scope, so this task makes no lasting choice about them.
Alternatives: an ADR on delivery guarantees for purchase.submitted, covering the confirm gate, no outbox and no mandatory flag.

## L-015 · observation · technical-writer · 2026-12-01T17:17Z
What: contracts/cart.openapi.yaml says a checkout 502 means the broker did not take the event, but the event can still reach the queue: after a confirm timeout, or when the caller's 6-second GenServer.call times out and Cart.Broker publishes the queued message afterwards. In the second case a publish that then fails is also logged twice (caller and process), against "once" in the judged criteria and the Cart.Broker moduledoc. The contract and the code are outside the technical writer's paths.
Evidence: apps/cart/lib/cart/broker.ex, publish/5 (catch :exit, {:timeout, _}) and handle_call({:publish, ...}), which does not check whether the caller still waits; the 502 description on checkout in contracts/cart.openapi.yaml. Read from the code, not reproduced.

## L-016 · ruling · reviewer · 2026-12-01T17:20Z
Refs: L-001
Verdict: accept

## L-017 · ruling · reviewer · 2026-12-01T17:20Z
Refs: L-002
Verdict: accept

## L-018 · ruling · reviewer · 2026-12-01T17:20Z
Refs: L-003
Verdict: accept

## L-019 · ruling · reviewer · 2026-12-01T17:20Z
Refs: L-004
Verdict: accept

## L-020 · ruling · reviewer · 2026-12-01T17:20Z
Refs: L-005
Verdict: accept

## L-021 · ruling · reviewer · 2026-12-01T17:20Z
Refs: L-006
Verdict: accept

## L-022 · ruling · reviewer · 2026-12-01T17:20Z
Refs: L-007
Verdict: accept

## L-023 · ruling · reviewer · 2026-12-01T17:20Z
Refs: L-013
Verdict: accept

## L-024 · ruling · reviewer · 2026-12-01T17:20Z
Refs: L-014
Verdict: accept

## L-025 · decision · engineer · 2026-12-01T17:25Z
Refs: plan#judged-criteria, plan#outcome-11, I-001, I-002, L-015
Where: apps/cart/lib/cart/broker.ex:150
What: Each publish request carries the caller's deadline (monotonic ms, taken before the 6-second call starts). Cart.Broker bounds the confirm wait by min(5 s, time left less a 0.5 s reply margin), drops without publishing a request whose time ran out while it waited its turn, and is the one place that logs a publish failure: it logs every failure once, adding "after the caller gave up waiting" when it finds it past the deadline, and logs a confirm that came after the caller gave up. The caller no longer logs its call timeout; it logs only when Cart.Broker is not running. publish/6 takes a :timeout option for the tests; the fake broker gains publish and confirm delays. The checkout 502 description in contracts/cart.openapi.yaml now says the broker did not confirm the event in time, lists every cause, and says a 502 does not prove the event missed the queue.
Why: I-001: the old caller-side timeout logged once and the process logged again, and a request queued past its caller's deadline was still published. I-002: the contract said "did not take", which a confirm timeout does not prove.
Alternatives: skip only requests already past the deadline (still publishes with a confirm wait that outlives the caller); keep the caller's timeout log and suppress the process's log after the deadline (a sub-millisecond window logs nothing); a configurable confirm timeout on the process instead of a per-call option. Residual: a client publish that blocks past the deadline still sends the message, now logged once.

## L-026 · decision · technical-writer · 2026-12-01T17:26Z
Refs: plan#judged-criteria, plan#outcome-11, L-013, L-025, I-001, I-002
Where: apps/cart/README.md:52
What: After the deadline fix, I rewrote the cart README's checkout failure text against the code. It lists every 502 cause, including the long wait for a turn and a Cart.Broker that is not running. It states the confirm bound (5 seconds, or the time left less 0.5 s) and that a message is dropped when 0.5 s or less remains at its turn. The claim in L-013 that one queued publish can log two warnings no longer holds, and the README no longer says it. L-014 stands: the caller's deadline is local to cart, so it needs no ADR.
Why: The engineer's README edit said cart does not publish a message whose checkout would give up before the confirm. The code cannot know that: with more than 0.5 s left it publishes, and the confirm can still come too late.
Alternatives: keep the engineer's wording; give only the 6-second caller bound and leave the confirm bound to the moduledoc.

## L-027 · observation · technical-writer · 2026-12-01T17:26Z
What: The Cart.Broker moduledoc says the process drops a request whose caller would give up before the confirm. The code drops a request only when 0.5 s or less remains at its turn. Otherwise it publishes, and the confirm can still come too late. The moduledoc is outside the technical writer's paths.
Evidence: apps/cart/lib/cart/broker.ex, the moduledoc against handle_call({:publish, ...}) and confirm_wait/1.

## L-028 · ruling · reviewer · 2026-12-01T17:29Z
Refs: L-025
Verdict: accept

## L-029 · ruling · reviewer · 2026-12-01T17:29Z
Refs: L-026
Verdict: accept

## L-030 · none · engineer · 2026-12-01T17:30Z
Refs: I-003, I-004, plan#judged-criteria

## L-031 · none · technical-writer · 2026-12-01T17:31Z
Refs: L-026, L-030, I-003, I-004
