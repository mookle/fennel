# Log

## L-001 · decision · engineer · 2026-12-21T09:37Z
Refs: plan#outcome-7
Where: apps/product/internal/consumer/handle.go:120
What: When the database is unreachable, the start of the wait replaces the usual "could not apply" warning: one warning line whose reason is the failed check's error, with the write's error as write_error and the order_id. A SIGTERM that ends the wait logs one info line saying so.
Why: Outcome 7 asks for the start of each wait to be logged once at warning level with the reason. Two warnings for one failure would make the start ambiguous. The plan does not say what to log when SIGTERM ends the wait, and silence would leave the requeue unexplained.
Alternatives: keep the write's warning and add a second for the wait; log nothing at the SIGTERM end.

## L-002 · decision · engineer · 2026-12-21T09:37Z
Refs: plan#facts
Where: apps/product/internal/consumer/consumer.go:57
What: The database check is a new Database interface (PingContext), passed to consumer.New as a fourth argument; main passes its *sql.DB. Handle gains a ctx argument, which consume passes from Run.
Why: The Facts say Handle needs a context that ends on SIGTERM, and that *sql.DB has PingContext. A separate interface keeps Stock as it is and lets the unit tests fake the check. Both are internal to apps/product, so no public API changes.
Alternatives: add Ping to the Stock interface and to inventory.Store.

## L-003 · decision · engineer · 2026-12-21T09:37Z
Refs: plan#tests
Where: tests/system/support/services.py:270
What: The Outcome 6 scenario starts its own product on a Postgres of its own and stops that, rather than the run's product-db. It publishes order.accepted one at a time until the container's log shows a wait, and then checks the run's product logs the held order_id. Starting a scenario's own Postgres moved from steps/order.py into support/services.py (Postgres, start_postgres), and the steps "the scenario's Postgres stops/starts again" into steps/common.py, since order and product both use them.
Why: Stopping the run's product-db would leave nobody to take the message back off the queue, and the run's product can take it only once the container has requeued it, which proves Outcome 6's "goes back to product.order.accepted". Rule 15 puts a step both domains use in common.py and non-step code in support/.
Alternatives: stop the run's product-db for this scenario too, and prove the requeue through the stock after restore.

## L-004 · decision · engineer · 2026-12-21T09:37Z
Refs: plan#tests
Where: tests/system/support/settings.py:26
What: The Outcome 4 scenario keeps product-db stopped for 10 seconds (settings.DB_OUTAGE) after product logs its wait, and publishes 3 messages of 1 of shop A's SKU and 2 of shop B's.
Why: The plan says "long enough that the scenario fails against the code before this change"; before the change the delivery limit was spent in under a second, and 10 seconds spans several 2-second checks.
Alternatives: a shorter outage of one check.

## L-005 · observation · engineer · 2026-12-21T09:37Z
What: docs/services/product.md line 156 still says a failed write requeues the message, with no wait for an unreachable database. It is outside the engineer's write scope, so the technical writer should bring it in line with apps/product/README.md and contracts/events.md (judged criterion 1).
Evidence: docs/services/product.md:156

## L-006 · observation · engineer · 2026-12-21T09:37Z
What: The Docker daemon is not running on this host, so the engineer could not run the Postgres-backed Go tests, tests/system/run.sh, or the check that the Outcome 4 scenario fails against the code before this change. The Go unit tests (go test -race ./internal/consumer), go vet, gofmt, ruff, behave --dry-run (no undefined steps) and the support pytest pass.
Evidence: docker compose up -d --wait product-db: "failed to connect to the docker API at unix:///home/mathew/.docker/desktop/docker.sock ... no such file or directory"; /var/run/docker.sock is absent.

## L-007 · decision · technical-writer · 2026-12-21T09:38Z
Refs: plan#facts, L-005
Where: docs/services/product.md:156
What: The service doc gains a short summary of the wait and points to contracts/events.md for the rules. apps/product/README.md stays as the engineer wrote it, with no note on RabbitMQ's 30-minute limit on an unacked message. No ADR.
Why: The rules already stand in the contract and the README, so a third full copy would drift. In handle.go the consumer stays in the wait after a channel closure and takes no new delivery, so the README's "one delivery" needs no qualification. The plan rules out an ADR.
Alternatives: repeat the intervals and logging in the service doc; add the 30-minute limit to the README.

## L-008 · observation · technical-writer · 2026-12-21T09:38Z
What: Commit 9589ef6 adds compiled Python files under tests/system/support/__pycache__/ to the repository. They are build output, and they are outside the technical writer's write scope.
Evidence: git diff main...HEAD --stat -- tests/system/support

## L-009 · ruling · reviewer · 2026-12-21T09:44Z
Refs: L-001
Verdict: accept

## L-010 · ruling · reviewer · 2026-12-21T09:44Z
Refs: L-002
Verdict: accept

## L-011 · ruling · reviewer · 2026-12-21T09:44Z
Refs: L-003
Verdict: accept

## L-012 · ruling · reviewer · 2026-12-21T09:44Z
Refs: L-004
Verdict: accept

## L-013 · ruling · reviewer · 2026-12-21T09:44Z
Refs: L-007
Verdict: accept

## L-014 · decision · engineer · 2026-12-21T10:12Z
Refs: plan#tests, I-002
Where: tests/system/support/settings.py:22
What: The Outcome 4 scenario publishes 2 order.accepted, not 3, and keeps product-db stopped for 90 seconds (settings.DB_OUTAGE) after product logs its wait, not 10. This replaces L-004.
Why: Against main's apps/product, a failed write with product-db stopped takes about 2 seconds, not milliseconds, because product-db's name no longer resolves (product's log: "lookup product-db on 127.0.0.11:53: no such host", 8 failures in 14 seconds). With L-004's 3 messages and 10 seconds, the scenario passed against the old code with its wait-log assertion disabled. With 2 messages and 90 seconds it fails against the old code: "the available quantities are {'A': 1000, 'B': 1000} after 30 seconds, want {'A': 998, 'B': 996}". Against HEAD it passes. Of the old code's runs, the unmodified scenario fails first at "product logs that it waits for its database" (no wait line after 30 seconds). For the stock check, that step was cut to only the sleep, so the outage matched HEAD's. 2 is the fewest messages "more than one" allows, and the fewest gives the shortest outage that still fails the old code.
Alternatives: keep 3 messages and stop product-db for about 150 seconds; make each failed write fast by another means than stopping the container, which the plan rules out.

## L-015 · observation · engineer · 2026-12-21T10:12Z
What: The plan's premise that a failed write takes milliseconds while the database is down does not hold for a stopped product-db container under Compose: each write fails after about 2 seconds, so the old code spent the delivery limit in about 40 seconds per message in hand, not under a second. The fault is still real, and Outcome 4's scenario now proves it.
Evidence: product's log against main's apps/product during the @024-outcome-4 run, failures 09:59:52.98, 09:59:55.41, 09:59:58.08, 09:59:58.38, 10:00:00.57, 10:00:04.66, 10:00:06.83, 10:00:06.89, each "hostname resolving error: lookup product-db on 127.0.0.11:53: no such host".

## L-016 · observation · engineer · 2026-12-21T10:12Z
What: .gitignore does not ignore __pycache__/, so running pytest or behave on the host leaves compiled files that git add -A commits, as commit 9589ef6 did (I-001). This stage removes them from the branch. A line "__pycache__/" in .gitignore would stop it recurring, and dotfiles are outside the engineer's write scope.
Evidence: .gitignore holds only docs/decisions/scratch, .tasks/*/.hooks/, .tasks/current and .env.

## L-017 · observation · engineer · 2026-12-21T10:12Z
What: Docker Desktop was stopped when this stage began (systemctl --user: docker-desktop.service inactive). The engineer started it with systemctl --user start docker-desktop to run the system suite for I-002 and I-003. scripts/check.sh then exited 0, with 49 scenarios passed, @024-outcome-4 and @024-outcome-6 among them.
Evidence: scripts/check.sh exit 0; "49 scenarios passed, 0 failed, 0 skipped".

## L-018 · none · technical-writer · 2026-12-21T10:12Z
Refs: plan#judged-criteria, L-007, L-014, L-015

## L-019 · ruling · reviewer · 2026-12-21T10:22Z
Refs: L-014
Verdict: accept
