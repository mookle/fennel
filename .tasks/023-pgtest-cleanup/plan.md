# Task: Report a failed test schema setup, and move `catalogue` onto `pgtest`

When the setup of a test schema fails after the schema exists, `pgtest.Open` panics with a nil function call. The real error is lost, and the schema stays in the database. `internal/catalogue/store_test.go` holds its own copy of the code, with the same bug. This task fixes `pgtest.Open` and removes the copy.

## Outcome

1. When the setup fails after `CREATE SCHEMA` succeeds, `pgtest.Open` returns an error that wraps the cause, and does not panic.
2. After the failure in Outcome 1, the schema that `Open` created no longer exists in the database.
3. With `FENNEL_PRODUCT_DSN` set, the `internal/catalogue` tests run in a schema that `pgtest.Open` creates, and pass.
4. With `FENNEL_PRODUCT_DSN` unset, `go test ./...` in `apps/product` still passes, and the tests that need Postgres skip.
5. `scripts/check.sh` exits 0.

## Judged criteria

- `internal/pgtest` holds the only code that creates, migrates and loads a fixture schema. Nothing of `openFixture`, or of its own DSN constant, remains in `internal/catalogue`.
- No existing assertion in the `internal/catalogue` tests changes.

## Out of scope

- Any change to a file that is not a test, `internal/pgtest` or `apps/product/README.md`.
- `cmd/product/prepare_test.go`. Its tests create an empty schema for each test on purpose (`apps/product/README.md`, "Testing").
- Removing schemas that earlier runs left behind.

## Facts

- Cause: `Open` has named results, so `return nil, nil, fmt.Errorf(...)` sets `drop` to nil before the deferred function calls it (`apps/product/internal/pgtest/pgtest.go`). Hold the cleanup in a local variable, call that in the deferred function, and return it on success (code review, finding 1).
- `Open` keeps its signature. On an error, its callers return before they use `db` or `drop`, so both stay nil.
- User, planning: fix both copies by moving `catalogue` onto `pgtest`. This reverses the choice task 022 recorded, to leave `catalogue` with its own copy.
- `internal/consumer/stock_test.go` shows how a package calls `pgtest.Open` from `TestMain`. `catalogue` passes the prefix `catalogue` and the fixture `testdata/catalogue.sql`.
- Prove Outcome 1 and 2 with one test in `internal/pgtest` that passes a fixture with invalid SQL. Use a prefix unique to the test, so it can look for a leftover schema by name without seeing another run's. The test skips when `FENNEL_PRODUCT_DSN` is unset, as the other database tests do.
- Outcome 3, 4 and 5 are proved by running the commands. No system scenario is needed, because no service behaviour changes.
- `apps/product/README.md`, "Testing", names the packages that use `internal/pgtest`. Add `internal/catalogue`.
- Prose and comments follow `docs/AUTHORING.md`.

## Revisions

### r001
Refs: L-008
- Docker engine spun up. N.B. This is a local system issue.
