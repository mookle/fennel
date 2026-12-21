// Package inventory owns the stock of each SKU, and applies each accepted
// Order to it (ADR-0005).
//
// An accepted Order lowers the stock of each of its SKUs by the quantity of
// its line, once. The decrement is unconditional: the stock can fall below
// zero, and nothing refuses or caps it, so an oversell stays on record. The
// read that reports the stock to callers shows a value below zero as 0
// (internal/catalogue).
package inventory

import (
	"context"
	"database/sql"
	"fmt"
	"slices"

	"github.com/google/uuid"
)

// Line is one line of an accepted Order: an SKU, and the quantity the shop
// committed to.
type Line struct {
	SkuID    uuid.UUID
	Quantity int32
}

// Result says what Accept did with an Order.
type Result struct {
	// Repeat is true when the Order was already applied, so Accept changed
	// nothing.
	Repeat bool

	// Skipped holds the lines whose SKU does not exist, in sku_id order.
	// Accept wrote nothing for them.
	Skipped []Line
}

// Store applies accepted Orders to the stock in Postgres.
type Store struct {
	db *sql.DB
}

// NewStore wraps a pool. The caller owns the pool and closes it.
func NewStore(db *sql.DB) *Store {
	return &Store{db: db}
}

// markProcessed records the Order. It inserts no row when the order_id is
// already there, which is how Accept tells a repeat. A transaction that
// inserts the same order_id at the same moment waits for this one, and
// inserts nothing once this one commits.
const markProcessed = `
INSERT INTO processed_events (order_id) VALUES ($1)
    ON CONFLICT (order_id) DO NOTHING`

// decrement lowers the stock of one SKU by $2, or creates its stock row at
// minus $2 when it has none. It reads skus, so it writes nothing, and
// affects no row, when the SKU does not exist. now() is the start of the
// transaction, so an inserted row's created_at equals its updated_at, and
// every row the transaction writes carries the time its processed_events
// row does (ADR-0018, ADR-0025).
const decrement = `
INSERT INTO sku_stock (sku_id, available_quantity, created_at, updated_at)
SELECT s.id, -$2::integer, now(), now()
  FROM skus s
 WHERE s.id = $1
    ON CONFLICT (sku_id) DO UPDATE
   SET available_quantity = sku_stock.available_quantity + EXCLUDED.available_quantity,
       updated_at = EXCLUDED.updated_at`

// Accept applies the Order orderID to the stock, in one transaction: it
// records the order_id in processed_events, and lowers the stock of each
// line's SKU by the line's quantity. A line whose SKU does not exist is
// skipped and reported in the Result. When the order_id is already recorded,
// Accept changes nothing and reports a repeat, whatever lines holds.
//
// The caller passes at most one line for each SKU. Accept writes the SKUs in
// sku_id order, so two transactions never wait on each other's rows in
// opposite orders.
//
// When any write fails, ctx included, Accept returns the error and stores
// nothing.
func (s *Store) Accept(ctx context.Context, orderID uuid.UUID, lines []Line) (Result, error) {
	tx, err := s.db.BeginTx(ctx, nil)
	if err != nil {
		return Result{}, fmt.Errorf("inventory: begin: %w", err)
	}
	// A rollback after the commit does nothing.
	defer tx.Rollback()

	marked, err := tx.ExecContext(ctx, markProcessed, orderID)
	if err != nil {
		return Result{}, fmt.Errorf("inventory: record order %s: %w", orderID, err)
	}
	n, err := marked.RowsAffected()
	if err != nil {
		return Result{}, fmt.Errorf("inventory: record order %s: %w", orderID, err)
	}
	if n == 0 {
		// The transaction wrote nothing. It commits all the same, so a
		// caller acks every message, a repeat included, after a commit.
		if err := tx.Commit(); err != nil {
			return Result{}, fmt.Errorf("inventory: commit repeat order %s: %w", orderID, err)
		}
		return Result{Repeat: true}, nil
	}

	sorted := slices.Clone(lines)
	slices.SortFunc(sorted, func(a, b Line) int {
		return slices.Compare(a.SkuID[:], b.SkuID[:])
	})

	var result Result
	for _, l := range sorted {
		written, err := tx.ExecContext(ctx, decrement, l.SkuID, l.Quantity)
		if err != nil {
			return Result{}, fmt.Errorf("inventory: decrement %s for order %s: %w", l.SkuID, orderID, err)
		}
		n, err := written.RowsAffected()
		if err != nil {
			return Result{}, fmt.Errorf("inventory: decrement %s for order %s: %w", l.SkuID, orderID, err)
		}
		if n == 0 {
			result.Skipped = append(result.Skipped, l)
		}
	}

	if err := tx.Commit(); err != nil {
		return Result{}, fmt.Errorf("inventory: commit order %s: %w", orderID, err)
	}
	return result, nil
}
