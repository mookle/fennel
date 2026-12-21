// Package pgtest gives a package's tests a Postgres schema of their own, as
// the protocol in apps/product/README.md ("Testing") asks: a schema with a
// random name, migrated and loaded with the package's fixture, which every
// connection of the returned pool resolves names in first.
//
// Only tests import it.
package pgtest

import (
	"context"
	"database/sql"
	"fmt"
	"os"
	"strings"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5"
	"github.com/jackc/pgx/v5/stdlib"
	"github.com/pressly/goose/v3"

	"github.com/mookle/fennel/apps/product/migrations"
)

// DSNEnv names the environment variable that points the tests at a Postgres
// server. Compose runs one (ADR-0033). The tests skip when it is unset, so
// `go test ./...` passes without a database.
const DSNEnv = "FENNEL_PRODUCT_DSN"

// Open creates the schema <prefix>_test_<random>, migrates it, and runs the
// SQL in the file fixture in it. It returns a pool whose connections resolve
// names in that schema first, and drop, which closes the pool and removes
// the schema. It returns a nil pool and a drop that does nothing when
// DSNEnv is unset.
func Open(ctx context.Context, prefix, fixture string) (db *sql.DB, drop func(), err error) {
	dsn := os.Getenv(DSNEnv)
	if dsn == "" {
		return nil, func() {}, nil
	}

	// Ensure the DSN is good before CREATE SCHEMA.
	cfg, err := pgx.ParseConfig(dsn)
	if err != nil {
		return nil, nil, fmt.Errorf("parse %s: %w", DSNEnv, err)
	}

	admin, err := sql.Open("pgx", dsn)
	if err != nil {
		return nil, nil, fmt.Errorf("open %s: %w", DSNEnv, err)
	}

	schema := prefix + "_test_" + strings.ReplaceAll(uuid.NewString(), "-", "")
	if _, err := admin.ExecContext(ctx, "CREATE SCHEMA "+schema); err != nil {
		admin.Close()
		return nil, nil, fmt.Errorf("create schema: %w", err)
	}

	cfg.RuntimeParams["search_path"] = schema
	pool := stdlib.OpenDB(*cfg)

	// The error returns below set the named results db and drop to nil
	// before the deferred call runs, so the cleanup reads locals instead.
	cleanup := func() {
		pool.Close()
		if _, err := admin.ExecContext(context.Background(), "DROP SCHEMA "+schema+" CASCADE"); err != nil {
			fmt.Fprintf(os.Stderr, "pgtest: drop schema %s: %v\n", schema, err)
		}
		admin.Close()
	}
	defer func() {
		if err != nil {
			cleanup()
		}
	}()

	provider, err := goose.NewProvider(goose.DialectPostgres, pool, migrations.FS)
	if err != nil {
		return nil, nil, fmt.Errorf("load migrations: %w", err)
	}
	if _, err := provider.Up(ctx); err != nil {
		return nil, nil, fmt.Errorf("migrate: %w", err)
	}

	sqlText, err := os.ReadFile(fixture)
	if err != nil {
		return nil, nil, fmt.Errorf("read fixture: %w", err)
	}
	if _, err := pool.ExecContext(ctx, string(sqlText)); err != nil {
		return nil, nil, fmt.Errorf("load fixture: %w", err)
	}
	return pool, cleanup, nil
}
