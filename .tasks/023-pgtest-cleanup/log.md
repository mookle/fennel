# Log

## L-001 · decision · engineer · 2026-12-21T09:32Z
Refs: plan#facts
Where: apps/product/internal/pgtest/pgtest.go:58
What: Hold the pool in a local `pool` as well as the cleanup in a local `cleanup`, and use `pool` for the migrations, the fixture and the return.
Why: The Facts name only `drop`, but the cleanup also called `db.Close()` through the named result, which the error returns set to nil too, so the deferred call would still panic in `(*sql.DB).Close`.
Alternatives: keep `db` and only move `drop` into a local, the literal reading, which leaves a nil-pointer panic.

## L-002 · decision · engineer · 2026-12-21T09:32Z
Refs: plan#outcome-1, plan#outcome-2
Where: apps/product/internal/pgtest/pgtest_test.go:16
What: The test writes its invalid fixture to t.TempDir(), checks that the error wraps the cause with errors.As to *pgconn.PgError, and builds its prefix from "pgtest_" and 12 random hex characters.
Why: A random prefix holds only this run's schema, so a leftover from another run cannot match. A Postgres error from the fixture is the cause Outcome 1 names. A temp file keeps a deliberately broken fixture out of testdata/.
Alternatives: a fixed prefix such as "pgtestfail", which a crashed earlier run could leave behind; testdata/invalid.sql; check only that err is non-nil.

## L-003 · observation · engineer · 2026-12-21T09:32Z
What: I could not run the Postgres-backed tests (Outcomes 1, 2, 3 and 5) in this session, because Docker Desktop is not running.
Evidence: `docker compose ps` fails with "dial unix /home/mathew/.docker/desktop/docker.sock: connect: no such file or directory", and nothing listens on 5432 or 54321. `go test ./...` with no DSN passes in apps/product, and `go vet ./internal/...` and `gofmt -l .` are clean.

## L-004 · none · technical-writer · 2026-12-21T09:32Z
Refs: plan#facts, plan#outcome-1, L-001, L-002

## L-005 · ruling · reviewer · 2026-12-21T09:36Z
Refs: L-001
Verdict: accept

## L-006 · ruling · reviewer · 2026-12-21T09:36Z
Refs: L-002
Verdict: accept

## L-007 · observation · reviewer · 2026-12-21T09:36Z
What: The full suite cannot run in this session, because the Docker daemon is not running, so Outcomes 1, 2, 3 and 5 are unproven and the review is not recorded.
Evidence: `scripts/run-checks.sh` stops at `docker compose up -d --wait order-db` with "failed to connect to the docker API at unix:///home/mathew/.docker/desktop/docker.sock". Without a DSN, `gofmt -l .`, `go vet ./...` and `go test ./...` in apps/product pass, and the Postgres tests skip (Outcome 4).

## L-008 · question · reviewer · 2026-12-21T09:36Z
Question: Will you start the Docker daemon so `scripts/run-checks.sh` can run?
Options: start Docker and resume the review; or accept the work with Outcomes 1, 2, 3 and 5 unproven.
Recommendation: Start Docker and resume. The review then only needs the suite run. It found no issues.
Evidence: `docker compose up -d --wait order-db` fails with "failed to connect to the docker API at unix:///home/mathew/.docker/desktop/docker.sock" (L-007, and L-003 before it).

## L-009 · observation · reviewer · 2026-12-21T10:02Z
What: Five `Order.ConsumerTest` tests failed once and passed on the next run, with no change to `apps/order`. They look timing-sensitive. This task does not touch `apps/order`.
Evidence: The first `scripts/run-checks.sh` after the Docker engine started gave "Result: 171/176 passed". Each failure was an `assert_receive` that timed out after 100ms, for example `assert_receive {:fake_reject, ^ref, 7, opts}` at test/order/consumer_test.exs:358. The rerun passed all 176.
