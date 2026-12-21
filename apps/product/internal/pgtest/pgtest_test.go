package pgtest

import (
	"context"
	"database/sql"
	"errors"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"github.com/google/uuid"
	"github.com/jackc/pgx/v5/pgconn"
)

func TestOpenReportsAFailedFixtureAndDropsTheSchema(t *testing.T) {
	dsn := os.Getenv(DSNEnv)
	if dsn == "" {
		t.Skipf("%s is unset, so there is no database to open", DSNEnv)
	}

	// The fixture fails after CREATE SCHEMA and the migrations succeed.
	fixture := filepath.Join(t.TempDir(), "invalid.sql")
	if err := os.WriteFile(fixture, []byte("NOT SQL AT ALL;"), 0o600); err != nil {
		t.Fatal(err)
	}

	// The prefix is this run's own, so a schema another run left behind
	// cannot match it.
	prefix := "pgtest_" + strings.ReplaceAll(uuid.NewString(), "-", "")[:12]

	db, drop, err := Open(context.Background(), prefix, fixture)
	if err == nil {
		drop()
		t.Fatal("Open succeeded with a fixture of invalid SQL")
	}
	if db != nil || drop != nil {
		t.Errorf("Open gave db %v and drop %v with its error, want both nil", db, drop != nil)
	}
	var pgErr *pgconn.PgError
	if !errors.As(err, &pgErr) {
		t.Errorf("Open gave %v, which does not wrap the Postgres error", err)
	}

	admin, err := sql.Open("pgx", dsn)
	if err != nil {
		t.Fatal(err)
	}
	defer admin.Close()

	var left []string
	rows, err := admin.QueryContext(t.Context(),
		`SELECT nspname FROM pg_namespace WHERE starts_with(nspname, $1)`, prefix+"_test_")
	if err != nil {
		t.Fatal(err)
	}
	defer rows.Close()
	for rows.Next() {
		var name string
		if err := rows.Scan(&name); err != nil {
			t.Fatal(err)
		}
		left = append(left, name)
	}
	if err := rows.Err(); err != nil {
		t.Fatal(err)
	}
	if len(left) != 0 {
		t.Errorf("the schema %v remains after the failed Open", left)
	}
}
