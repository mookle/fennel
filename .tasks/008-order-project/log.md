# Log

## L-001 · decision · engineer · 2026-12-01T16:34Z
Refs: plan#outcome-11
Where: apps/order/config/config.exs:9
What: The test run neither migrates at start (config :order, migrate: false in test) nor runs ecto.migrate through a mix alias.
Why: Outcome 11 says the repo test fails when order-db is unreachable; a migrate step before the run would abort mix test before any test runs.
Alternatives: a `test: ["ecto.migrate --quiet", "test"]` alias, which a later task with tables may want to add.

## L-002 · decision · engineer · 2026-12-01T16:34Z
Refs: plan#outcome-9, plan#judged-criteria
Where: apps/order/lib/order/application.ex:9
What: Order.Release.migrate/0 runs from Order.Application.start/2 before the supervisor starts, through Ecto.Migrator.with_repo. It first runs SELECT 1 and, on failure, returns an error naming host and port ("order cannot reach the database at H:P; the release cannot start without it"); the application start fails and the release exits 1.
Why: Outcome 9 wants an error that says the database is unreachable; the pool's own error advises on pool sizes, which misleads. The message leaves out the URL, which holds the password.
Alternatives: an Ecto.Migrator child in the supervision tree; passing the pool's error through.

## L-003 · decision · engineer · 2026-12-01T16:34Z
Refs: plan#facts
Where: apps/order/lib/order/health.ex:12
What: /healthz runs SELECT 1 in a supervised task (Order.Health.TaskSupervisor) bounded to 2 seconds, with query logging off.
Why: The plan says the probe is bounded to answer within the Compose healthcheck's 5-second timeout but names no figure; a task bound holds even if a connection hangs. The healthcheck probes every 5 seconds, so debug query logs would flood the output.
Alternatives: rely on DBConnection's :timeout alone; a bound closer to 5 seconds.

## L-004 · decision · engineer · 2026-12-01T16:34Z
Refs: plan#judged-criteria, plan#out-of-scope
Where: apps/order/priv/repo/migrations/.gitkeep
What: An empty .gitkeep holds priv/repo/migrations in git, and the Dockerfile copies priv.
Why: The judged criterion wants a later task to add a migration file and nothing else; without the directory in git, COPY priv fails, and that task would also have to edit the Dockerfile. .gitkeep is not a migration, so it is not the empty or placeholder migration the plan rules out.
Alternatives: leave priv out of the Dockerfile until a migration exists.

## L-005 · decision · engineer · 2026-12-01T16:34Z
Refs: plan#outcome-8
Where: apps/order/lib/order/health.ex
What: Recovery after the database returns relies on DBConnection's default reconnect backoff (up to 30 seconds), with no tuning.
Why: Outcome 8 sets no time limit; the acceptance test waits up to 60 seconds and recovery took a few seconds in practice.
Alternatives: lower backoff_max on the repo.

## L-006 · observation · engineer · 2026-12-01T16:34Z
What: The apps/order block in scripts/check.sh unsets FENNEL_ORDER_PRODUCT_TOKEN and FENNEL_ORDER_PRODUCT_URL, which order does not read, and does not start order-db before mix test, which the plan's Facts say the user's block would do. order's only variables are FENNEL_ORDER_DSN and FENNEL_ORDER_PORT.
Evidence: scripts/check.sh order block; check.sh passed here only because order-db was already up from the acceptance test.

## L-007 · observation · engineer · 2026-12-01T16:46Z
What: The apps/order block in scripts/check.sh runs `docker compose up order-db` without `-d`, so the step attaches to the container's logs and never returns; check.sh hangs there and mix test never runs. Without `--wait`, a detached start could also race the repo test against Postgres start-up. `docker compose up -d --wait order-db` would start it detached and return once it is healthy, which is what apps/order/README.md tells a reader to run.
Evidence: `timeout 20 docker compose up order-db` from apps/order printed "Attaching to order-db-1" and was killed at 20 seconds (exit 124), and the kill stopped order-db. With order-db started by `docker compose up -d --wait order-db`, the remaining steps of the block (deps.get, format --check-formatted, compile --warnings-as-errors, `env -u FENNEL_ORDER_DSN -u FENNEL_ORDER_PORT mix test`) pass: 19 tests, 0 failures, also with both variables set to bogus values in the outer shell.

## L-008 · none · engineer · 2026-12-01T16:46Z
Refs: plan#r001, plan#facts

## L-009 · decision · technical-writer · 2026-12-01T16:47Z
Refs: L-001, L-002, L-003, L-005
Where: apps/order/README.md
What: Write no ADR, and change no doc other than apps/order/README.md. The README now also says that the directory holds no migrations yet, that reconnection can lag by about 30 seconds, and that the test run leaves the schema as it finds it.
Why: The choices in L-001 to L-005 are local to order and easy to change, which is below the bar in docs/decisions/README.md. The change makes nothing wrong in the root README, ARCHITECTURE.md or docs/services/order.md, which describes the design of the domain. The earlier sentence that a new table needs only a migration file held for the release but not for mix test, which does not migrate.
Alternatives: an ADR for a /healthz that checks the database, which differs from cart; a note in docs/services/order.md about the current state of the service.

## L-010 · observation · engineer · 2026-12-01T17:14Z
What: tests/acceptance/006-compose-rabbitmq.test.sh is flaky at Outcome 13. It read order.purchase.submitted as holding 1 message right after Outcome 7 had taken the test's message off it with ack_requeue_false; a moment later rabbitmqctl showed 0 messages, ready and unacknowledged. The count rabbitmqctl list_queues reports for a quorum queue can lag the get, so Outcome 13 may want to poll for a few seconds before it fails.
Evidence: first scripts/check.sh run under r002 failed only there ("FAIL: order.purchase.submitted holds '1' messages, want 0"); list_queues straight after showed 0 0 0; five reruns of the test alone passed, and a second full scripts/check.sh run passed (7 passed, 0 failed).

## L-011 · none · engineer · 2026-12-01T17:14Z
Refs: plan#r002, plan#facts

## L-012 · none · technical-writer · 2026-12-01T17:15Z
Refs: plan#r001, plan#r002, L-009

## L-013 · ruling · reviewer · 2026-12-01T17:21Z
Refs: L-001
Verdict: accept

## L-014 · ruling · reviewer · 2026-12-01T17:21Z
Refs: L-002
Verdict: accept

## L-015 · ruling · reviewer · 2026-12-01T17:21Z
Refs: L-003
Verdict: accept

## L-016 · ruling · reviewer · 2026-12-01T17:21Z
Refs: L-004
Verdict: accept

## L-017 · ruling · reviewer · 2026-12-01T17:21Z
Refs: L-005
Verdict: accept

## L-018 · ruling · reviewer · 2026-12-01T17:21Z
Refs: L-009
Verdict: accept

## L-019 · observation · reviewer · 2026-12-01T17:21Z
What: All worktrees share the Compose project name `fennel` (compose.yaml `name: fennel`), so a check run in one worktree can rebuild, recreate or reuse containers that a parallel run in another worktree is testing against. The first scripts/check.sh run in this review failed 005 (its `docker run` containers vanished: "No such container: fennel-acc-005-bad_token-...") and 006 (setup found 1 message on order.purchase.submitted), while `docker ps` showed fennel-rabbitmq-1 "Up 29 seconds", restarted mid-run by something outside this run. Both tests passed alone straight after, and a second full run passed 7 of 7. This may also explain the flake recorded in L-010.
Evidence: first run 5 passed, 2 failed; `docker ps` straight after showed rabbitmq up 29 seconds; reruns of 005 and 006 alone passed; second scripts/run-checks.sh exit 0.
