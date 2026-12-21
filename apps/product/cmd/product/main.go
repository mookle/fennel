// Command product serves the product catalogue over REST, and consumes the
// order.accepted events from RabbitMQ, each of which lowers the stock of its
// Order's SKUs.
//
// It reads its configuration from the environment, migrates its own
// database, seeds it when FENNEL_PRODUCT_SEED is true, and serves until
// SIGINT or SIGTERM. It connects to the broker in the background, so it
// serves while the broker is down. When a write fails and its database is
// unreachable, it holds the message and waits for the database before it
// requeues the message. On a signal it stops taking messages, finishes the
// write in hand or ends a wait for the database at once, and drains the
// requests in flight before it exits.
package main

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"log/slog"
	"net/http"
	"os"
	"os/signal"
	"syscall"
	"time"

	_ "github.com/jackc/pgx/v5/stdlib"
	"github.com/pressly/goose/v3"

	"github.com/mookle/fennel/apps/product/internal/catalogue"
	"github.com/mookle/fennel/apps/product/internal/consumer"
	"github.com/mookle/fennel/apps/product/internal/httpapi"
	"github.com/mookle/fennel/apps/product/internal/inventory"
	"github.com/mookle/fennel/apps/product/migrations"
	"github.com/mookle/fennel/apps/product/seeds"
)

const (
	// startupTimeout bounds the database ping, the migrations and the seed,
	// so a database that never answers fails the start rather than hanging
	// it.
	startupTimeout = 30 * time.Second

	// shutdownTimeout bounds the drain and the stop of the consumer, which
	// run side by side. Compose sends SIGKILL ten seconds after SIGTERM by
	// default, so both finish inside that. The consumer's message in hand
	// has 5 seconds of its own (internal/consumer), which fit inside this.
	shutdownTimeout = 8 * time.Second
)

func main() {
	slog.SetDefault(slog.New(slog.NewJSONHandler(os.Stdout, nil)))

	if err := run(); err != nil {
		slog.Error("product: exit", "err", err)
		os.Exit(1)
	}
}

func run() error {
	cfg, err := loadConfig(os.Environ())
	if err != nil {
		return err
	}

	ctx, stop := signal.NotifyContext(context.Background(), os.Interrupt, syscall.SIGTERM)
	defer stop()

	db, err := sql.Open("pgx", cfg.DSN)
	if err != nil {
		return fmt.Errorf("open database: %w", err)
	}
	defer db.Close()

	if err := prepare(ctx, db, cfg.Seed); err != nil {
		return err
	}

	store := catalogue.NewStore(db)
	srv := &http.Server{
		Addr:              cfg.Addr,
		Handler:           httpapi.RequireBearer(cfg.Callers, httpapi.New(store, store)),
		ReadHeaderTimeout: 5 * time.Second,
		ReadTimeout:       10 * time.Second,
		WriteTimeout:      30 * time.Second,
		IdleTimeout:       60 * time.Second,
	}

	// The names show which callers the environment configured, so a
	// misspelt variable shows up here rather than as a run of 401s. The
	// tokens never reach a log.
	names := make([]string, len(cfg.Callers))
	for i, c := range cfg.Callers {
		names[i] = c.Name
	}

	// The consumer stops when ctx is done, at the signal, or when the server
	// fails, so it never outlives run.
	consumeCtx, stopConsuming := context.WithCancel(ctx)
	defer stopConsuming()
	consumed := make(chan struct{})
	go func() {
		defer close(consumed)
		consumer.New(cfg.AMQPURL, inventory.NewStore(db), db, slog.Default()).Run(consumeCtx)
	}()

	serveErr := make(chan error, 1)
	go func() {
		slog.Info("product: listening", "addr", cfg.Addr, "callers", names)
		serveErr <- srv.ListenAndServe()
	}()

	select {
	case err := <-serveErr:
		return fmt.Errorf("serve: %w", err)
	case <-ctx.Done():
	}

	// A second signal during the drain kills the process at once.
	stop()
	slog.Info("product: shutting down")

	shutdownCtx, cancel := context.WithTimeout(context.Background(), shutdownTimeout)
	defer cancel()
	// ctx is done, so the consumer is already stopping while the server
	// drains.
	if err := srv.Shutdown(shutdownCtx); err != nil {
		return fmt.Errorf("shut down: %w", err)
	}
	if err := <-serveErr; !errors.Is(err, http.ErrServerClosed) {
		return fmt.Errorf("serve: %w", err)
	}
	select {
	case <-consumed:
	case <-shutdownCtx.Done():
		return errors.New("shut down: the consumer did not stop in time")
	}
	return nil
}

// prepare brings the schema up to date before the server takes a request,
// and then applies the seeds when seed is true. The binary embeds both, so a
// fresh volume needs nothing beyond `docker compose up` (ADR-0033).
func prepare(ctx context.Context, db *sql.DB, seed bool) error {
	ctx, cancel := context.WithTimeout(ctx, startupTimeout)
	defer cancel()

	if err := db.PingContext(ctx); err != nil {
		return fmt.Errorf("reach database: %w", err)
	}

	schema, err := goose.NewProvider(goose.DialectPostgres, db, migrations.FS)
	if err != nil {
		return fmt.Errorf("load migrations: %w", err)
	}
	if err := up(ctx, schema, "migrate", "product: migrated"); err != nil {
		return err
	}
	if !seed {
		return nil
	}

	// The seeds keep their own version table, so goose applies each one
	// once for each database, and a later start changes nothing.
	seeder, err := goose.NewProvider(goose.DialectPostgres, db, seeds.FS,
		goose.WithTableName(seeds.SeedVersionTable))
	if err != nil {
		return fmt.Errorf("load seeds: %w", err)
	}
	return up(ctx, seeder, "seed", "product: seeded")
}

// up applies what provider has not yet applied, and logs each one it
// applies with msg.
func up(ctx context.Context, provider *goose.Provider, step, msg string) error {
	results, err := provider.Up(ctx)
	if err != nil {
		return fmt.Errorf("%s: %w", step, err)
	}
	for _, r := range results {
		slog.Info(msg, "version", r.Source.Version, "path", r.Source.Path)
	}
	return nil
}
