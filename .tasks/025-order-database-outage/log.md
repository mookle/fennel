# Log

## L-001 · decision · engineer · 2026-12-21T12:48Z
Refs: plan#outcome-7
Where: apps/order/lib/order/consumer/lifeline.ex:1
What: The wait learns of the shutdown by monitoring Order.Consumer.Lifeline, an idle Agent that Order.Application starts as its last child, so the supervisor stops it first on SIGTERM. The wait ends on its :DOWN, and a failure while it is not running starts no wait.
Why: The plan leaves the mechanism open. Supervisor order makes the signal arrive before Broadway's drain, with no trap_exit or global state in the consumer, and a test can stop a lifeline of its own as SIGTERM would.
Alternatives: a System.trap_signal handler for SIGTERM, which replaces the release's own handler; Application.prep_stop setting a persistent_term flag that the wait polls, which ends the wait only at the next poll.

## L-002 · decision · engineer · 2026-12-21T12:48Z
Refs: plan#outcome-7
Where: apps/order/lib/order/consumer.ex:187
What: Once a database failure has happened while order shuts down, the processor requeues each message Broadway still hands it without a read or a write, and without a check.
Why: The plan says a failure in shutdown starts no wait, but each attempt on a database that is down still takes about 5 seconds before it fails (the pool's queue time in the logs), and with prefetch 10 the drained messages would hold order well past 8 seconds. The mark lives in the processor's process dictionary, since Broadway keeps no processor state handle_message/3 can change.
Alternatives: attempt every drained message, which breaks Outcome 7 with a backlog; check the database once per drained message, which costs 2 seconds each.

## L-003 · decision · engineer · 2026-12-21T12:48Z
Refs: plan#outcome-7
Where: apps/order/config/config.exs:13
What: Set the Repo's pool connections to shutdown: :brutal_kill.
Why: The SIGTERM scenario measured 7.2 to 8.2 seconds from signal to exit. The app stopped everything but the repo in 30 ms; the repo then took about 5 seconds, because each Postgrex connection traps exits and was blocked in a DNS lookup of the stopped database's host name, and the pool stops its 10 connections one at a time. With shutdown: 500 each was killed after 0.5 s, still 5 s in sum. With :brutal_kill the container exits about 1.1 s after the signal (FinishedAt against the SIGTERM log line, three runs). Every child that uses the pool stops before the repo, so nothing is cut off. The backoff is unchanged.
Alternatives: shutdown: 500 or 100, which keeps a graceful close but adds up per connection; a smaller pool, which changes throughput.

## L-004 · decision · engineer · 2026-12-21T12:48Z
Refs: plan#outcome-5, plan#outcome-6
Where: apps/order/lib/order/accepted.ex:46
What: Split Order.Accepted.publish/3 into a read (events/1) and Order.Accepted.publish_events/3, and have the consumer read the events inside the guarded database steps, then publish.
Why: Outcome 6 forbids a check after a failed publish, while "a database failure" includes reading the Orders to publish. publish/3 did both, so the consumer could not tell the two apart.
Alternatives: rescue around publish/3 and classify the exception, which the plan rules out ("the check decides, not the type of the error").

## L-005 · decision · engineer · 2026-12-21T12:48Z
Refs: plan#outcome-5
Where: apps/order/lib/order/consumer.ex:245
What: When the check right after a database failure succeeds, the consumer re-raises the original exception, so Broadway logs it and requeues the message exactly as before.
Why: Outcome 5 says "as it does today"; re-raising keeps today's error log and failure path rather than a new log line.
Alternatives: Message.failed with a reason, which changes what is logged.

## L-006 · decision · engineer · 2026-12-21T12:48Z
Refs: plan#outcome-2, plan#outcome-7
Where: apps/order/lib/order/consumer.ex:313
What: Each check runs in a task under Order.Health.TaskSupervisor, and the wait selects on the task's reply and the lifeline's :DOWN together. A check that crashes or returns anything but :ok counts as unreachable.
Why: Order.Health.check/2 takes up to 2 seconds; a SIGTERM during a check would otherwise wait for it, and Outcome 7 says the wait ends at once.
Alternatives: call the check inline, which delays the end of the wait by up to 2 seconds.

## L-007 · decision · engineer · 2026-12-21T12:48Z
Refs: plan#outcome-4
Where: tests/system/support/settings.py:29
What: The outage scenario keeps order-db stopped 180 seconds after order logs the wait, publishes 2 purchase.submitted, and allows EVENT_TIMEOUT + 30 seconds for the order.accepted after the start. The step that stops order-db registers restore_order first, which starts order-db and polls order's health until healthy.
Why: Before the change a failed write took about 4 seconds with order-db stopped, so 2 messages spent 20 deliveries in about 160 seconds. docker compose up --wait fails at once on an unhealthy order, so the cleanup polls instead.
Alternatives: a shorter outage with more messages, which depends more on the pool's timing.

## L-008 · decision · engineer · 2026-12-21T12:48Z
Refs: plan#outcome-7
Where: tests/system/features/resilience.feature:103
What: The SIGTERM scenario uses an order container of its own on a Postgres of its own, stops that Postgres, publishes until the container's own log shows the wait for one of its purchase_ids, then publishes 6 more so the container holds a backlog, and checks that the run's order publishes the held Purchase's order.accepted. The SIGTERM and exit steps, and await_consumer, moved from product.py to common.py and services.py, since both services use them now.
Why: The plan requires the test to be certain from the log that the container is in the wait; the backlog exercises the drain that the shutdown decision covers.
Alternatives: duplicate the steps for order, which behave refuses for identical step text.

## L-009 · decision · engineer · 2026-12-21T12:48Z
Refs: plan#outcome-9
Where: apps/order/test/test_helper.exs:17
What: Raise ExUnit's assert_receive_timeout to 1000 ms for the order tests.
Why: A message through the pipeline takes several transactions and can exceed 100 ms on a busy host; the longer timeout only delays a failure, and refute_receive keeps its own timeouts.
Alternatives: an explicit timeout on each assert_receive.

## L-010 · decision · engineer · 2026-12-21T12:48Z
Refs: plan#judged-criteria
Where: contracts/events.md:181
What: Edited only "Consumer behaviour (`order`)" step 5 in contracts/events.md, worded as task 024's product step 4. apps/order/README.md and docs/services/order.md are left to the technical writer.
Why: The plan's Documentation facts give the engineer contracts/events.md because the writer cannot write contracts/; the rest of the judged documentation is the writer's.
Alternatives: edit apps/order/README.md as well, which overlaps the writer's stage.

## L-011 · decision · engineer · 2026-12-21T12:48Z
Refs: plan#tests
Where: tests/system/features/steps/order.py:410
What: Confirmed the outage scenario fails against the code before this change. With the old consumer, the step that waits for the log fails first (the old code logs no wait); with that step bypassed temporarily, no order.accepted of the 2 Purchases arrived within 60 seconds of order-db starting again ("0 of 4 order.accepted ... within 60 seconds"): both were dead-lettered during the 180-second outage.
Why: The plan asks to confirm and record it.
Alternatives: none.

## L-012 · observation · engineer · 2026-12-21T12:48Z
What: Building the order image fails intermittently at `mix deps.get --only prod` once its Docker cache layer is invalidated.
Evidence: `docker compose build order` after a change to apps/order/config/config.exs failed with "process \"/bin/sh -c mix deps.get --only prod\" did not complete successfully: exit code: 1" and output listing hex audit advisories (EEF-CVE-2026-137152 for decimal, EEF-CVE-2026-129527 for hpax); the next build of the same tree succeeded. scripts/check.sh and tests/system/run.sh can fail on this alone.

## L-013 · observation · engineer · 2026-12-21T13:28Z
What: @025-outcome-7 failed once, at 12:42 local time on 2026-12-21, at the step "until the container waits for its database". The cause is unknown. The scenario passed on the four runs since.
Evidence: The failing run and the four passing runs of tests/system/run.sh --tags=@025-outcome-4,@025-outcome-7 by the previous engineer of this stage.

## L-014 · observation · engineer · 2026-12-21T13:28Z
What: @025-outcome-4 failed at 13:24 local time on 2026-12-21 on an extra order.accepted. The host was suspended from 12:58 to 13:24 during that run. The suspected cause is a redelivery after the suspension; this is not confirmed.
Evidence: The third run of the previous engineer's loop of tests/system/run.sh --tags=@025-outcome-4,@025-outcome-7 exited 1 at 13:24 with 1 scenario passed and 1 failed.

## L-015 · decision · technical-writer · 2026-12-21T13:33Z
Refs: plan#judged-criteria, L-002, L-003
Where: apps/order/README.md
What: apps/order/README.md carries the detail of the database wait, including the shutdown drain, the pool's kill on shutdown and RabbitMQ's 30-minute limit on unacked messages. docs/services/order.md summarises it and refers to contracts/events.md and the README. No new ADR.
Why: One place holds the detail, so it cannot drift. The plan settles that no ADR is needed, and L-002 and L-003 are local to order's shutdown.
Alternatives: repeat the detail in the service doc; an ADR for the wait.

## L-016 · ruling · reviewer · 2026-12-21T13:48Z
Refs: L-001
Verdict: accept

## L-017 · ruling · reviewer · 2026-12-21T13:48Z
Refs: L-002
Verdict: accept

## L-018 · ruling · reviewer · 2026-12-21T13:48Z
Refs: L-003
Verdict: accept

## L-019 · ruling · reviewer · 2026-12-21T13:48Z
Refs: L-004
Verdict: accept

## L-020 · ruling · reviewer · 2026-12-21T13:48Z
Refs: L-005
Verdict: accept

## L-021 · ruling · reviewer · 2026-12-21T13:48Z
Refs: L-006
Verdict: accept

## L-022 · ruling · reviewer · 2026-12-21T13:48Z
Refs: L-007
Verdict: accept

## L-023 · ruling · reviewer · 2026-12-21T13:48Z
Refs: L-008
Verdict: accept

## L-024 · ruling · reviewer · 2026-12-21T13:48Z
Refs: L-009
Verdict: accept

## L-025 · ruling · reviewer · 2026-12-21T13:48Z
Refs: L-010
Verdict: accept

## L-026 · ruling · reviewer · 2026-12-21T13:48Z
Refs: L-011
Verdict: accept

## L-027 · ruling · reviewer · 2026-12-21T13:48Z
Refs: L-015
Verdict: accept
