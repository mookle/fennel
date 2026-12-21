package inventory

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"os"
	"slices"
	"testing"
	"time"

	"github.com/google/uuid"

	"github.com/mookle/fennel/apps/product/internal/pgtest"
)

// The fixture's SKUs, by the test that owns each (testdata/inventory.sql).
const (
	firstSku    = "0195a300-0001-7000-8000-000000000001" // 10
	secondSku   = "0195a300-0002-7000-8000-000000000002" // 5
	lowSku      = "0195a300-0003-7000-8000-000000000003" // 1
	noStockSku  = "0195a300-0004-7000-8000-000000000004" // no stock row
	besideSku   = "0195a300-0005-7000-8000-000000000005" // 10
	repeatSku   = "0195a300-0006-7000-8000-000000000006" // 10
	otherSku    = "0195a300-0007-7000-8000-000000000007" // 10
	failLowSku  = "0195a300-0008-7000-8000-000000000008" // 10
	failHighSku = "0195a300-0009-7000-8000-000000000009" // the least integer
	timeoutSku  = "0195a300-0010-7000-8000-000000000010" // 10
	orderLowSku = "0195a300-0011-7000-8000-000000000011" // 10
	orderHiSku  = "0195a300-0012-7000-8000-000000000012" // 10
)

// fixtureTime is the created_at and updated_at of every fixture row.
var fixtureTime = time.Date(2026, 2, 1, 9, 0, 0, 0, time.UTC)

// fixtureDB holds the fixture schema. TestMain opens it, and it stays nil
// when no DSN is set.
var fixtureDB *sql.DB

func TestMain(m *testing.M) {
	os.Exit(run(m))
}

func run(m *testing.M) int {
	db, drop, err := pgtest.Open(context.Background(), "inventory", "testdata/inventory.sql")
	if err != nil {
		fmt.Fprintf(os.Stderr, "inventory: %v\n", err)
		return 1
	}
	defer drop()
	fixtureDB = db
	return m.Run()
}

// openStore writes the fixture, or skips the test when no DSN is set.
func openStore(t *testing.T) *Store {
	t.Helper()
	if fixtureDB == nil {
		t.Skipf("%s is unset, so there is no database to write", pgtest.DSNEnv)
	}
	return NewStore(fixtureDB)
}

func line(sku string, quantity int32) Line {
	return Line{SkuID: uuid.MustParse(sku), Quantity: quantity}
}

// stockRow is a sku_stock row, or its absence.
type stockRow struct {
	exists    bool
	quantity  int
	createdAt time.Time
	updatedAt time.Time
}

func readStock(t *testing.T, sku string) stockRow {
	t.Helper()
	var r stockRow
	err := fixtureDB.QueryRowContext(t.Context(),
		`SELECT available_quantity, created_at, updated_at FROM sku_stock WHERE sku_id = $1`, sku).
		Scan(&r.quantity, &r.createdAt, &r.updatedAt)
	if errors.Is(err, sql.ErrNoRows) {
		return r
	}
	if err != nil {
		t.Fatalf("read the stock of %s: %v", sku, err)
	}
	r.exists = true
	return r
}

// processed returns how many processed_events rows hold orderID, and the
// processed_at of the last.
func processed(t *testing.T, orderID uuid.UUID) (int, time.Time) {
	t.Helper()
	var (
		n  int
		at sql.NullTime
	)
	if err := fixtureDB.QueryRowContext(t.Context(),
		`SELECT COUNT(*), MAX(processed_at) FROM processed_events WHERE order_id = $1`, orderID).
		Scan(&n, &at); err != nil {
		t.Fatalf("read processed_events: %v", err)
	}
	return n, at.Time
}

func accept(t *testing.T, store *Store, orderID uuid.UUID, lines ...Line) Result {
	t.Helper()
	res, err := store.Accept(t.Context(), orderID, lines)
	if err != nil {
		t.Fatalf("Accept: %v", err)
	}
	return res
}

func TestAcceptLowersTheStockOfEachLine(t *testing.T) {
	store := openStore(t)
	order := uuid.New()

	res := accept(t, store, order, line(firstSku, 3), line(secondSku, 2))
	if res.Repeat || len(res.Skipped) != 0 {
		t.Errorf("Result = %+v, want a new Order with nothing skipped", res)
	}

	n, at := processed(t, order)
	if n != 1 {
		t.Fatalf("processed_events holds the order %d times, want once", n)
	}
	for sku, want := range map[string]int{firstSku: 7, secondSku: 3} {
		got := readStock(t, sku)
		if got.quantity != want {
			t.Errorf("the stock of %s is %d, want %d", sku, got.quantity, want)
		}
		// The write sets updated_at to its own time, which is the time the
		// transaction recorded the Order, and leaves created_at alone.
		if !got.updatedAt.Equal(at) {
			t.Errorf("updated_at of %s = %v, want the time of the write, %v", sku, got.updatedAt, at)
		}
		if !got.updatedAt.After(fixtureTime) {
			t.Errorf("updated_at of %s = %v, want it after the fixture's %v", sku, got.updatedAt, fixtureTime)
		}
		if !got.createdAt.Equal(fixtureTime) {
			t.Errorf("created_at of %s = %v, want %v", sku, got.createdAt, fixtureTime)
		}
	}
}

func TestAcceptTakesTheStockBelowZero(t *testing.T) {
	store := openStore(t)

	accept(t, store, uuid.New(), line(lowSku, 4))
	if got := readStock(t, lowSku).quantity; got != -3 {
		t.Fatalf("the stock is %d, want -3", got)
	}
	// A stock below zero falls further.
	accept(t, store, uuid.New(), line(lowSku, 2))
	if got := readStock(t, lowSku).quantity; got != -5 {
		t.Errorf("the stock is %d, want -5", got)
	}
}

func TestAcceptCreatesTheStockRowOfAnSkuThatHasNone(t *testing.T) {
	store := openStore(t)
	if readStock(t, noStockSku).exists {
		t.Fatal("the SKU has a stock row before the Order")
	}
	order := uuid.New()

	res := accept(t, store, order, line(noStockSku, 3))
	if len(res.Skipped) != 0 {
		t.Errorf("Skipped = %v, want none: the SKU exists", res.Skipped)
	}

	got := readStock(t, noStockSku)
	if !got.exists || got.quantity != -3 {
		t.Fatalf("the stock row is %+v, want one at -3", got)
	}
	if !got.createdAt.Equal(got.updatedAt) {
		t.Errorf("created_at %v and updated_at %v differ on a new row", got.createdAt, got.updatedAt)
	}
	if _, at := processed(t, order); !got.updatedAt.Equal(at) {
		t.Errorf("updated_at = %v, want the time of the write, %v", got.updatedAt, at)
	}
}

func TestAcceptSkipsALineWhoseSkuDoesNotExist(t *testing.T) {
	store := openStore(t)
	order := uuid.New()
	missing := uuid.New()

	res := accept(t, store, order, Line{SkuID: missing, Quantity: 2}, line(besideSku, 1))

	if want := []Line{{SkuID: missing, Quantity: 2}}; !slices.Equal(res.Skipped, want) {
		t.Errorf("Skipped = %v, want %v", res.Skipped, want)
	}
	if res.Repeat {
		t.Error("Repeat = true, want a new Order")
	}
	if got := readStock(t, besideSku).quantity; got != 9 {
		t.Errorf("the stock of the other line's SKU is %d, want 9", got)
	}
	if n, _ := processed(t, order); n != 1 {
		t.Errorf("processed_events holds the order %d times, want once", n)
	}
	var rows int
	if err := fixtureDB.QueryRowContext(t.Context(),
		`SELECT COUNT(*) FROM sku_stock WHERE sku_id = $1`, missing).Scan(&rows); err != nil {
		t.Fatal(err)
	}
	if rows != 0 {
		t.Errorf("sku_stock holds %d rows for the SKU that does not exist, want none", rows)
	}
}

func TestAcceptChangesNothingForARepeat(t *testing.T) {
	store := openStore(t)
	order := uuid.New()

	accept(t, store, order, line(repeatSku, 2))
	before := readStock(t, repeatSku)
	if before.quantity != 8 {
		t.Fatalf("the stock after the first is %d, want 8", before.quantity)
	}
	_, firstAt := processed(t, order)

	// The repeat holds other lines, and still changes nothing.
	res := accept(t, store, order, line(repeatSku, 5), line(otherSku, 1))
	if !res.Repeat || len(res.Skipped) != 0 {
		t.Errorf("Result = %+v, want a repeat with nothing skipped", res)
	}
	if after := readStock(t, repeatSku); after != before {
		t.Errorf("the stock row moved from %+v to %+v", before, after)
	}
	if got := readStock(t, otherSku); got.quantity != 10 || !got.updatedAt.Equal(fixtureTime) {
		t.Errorf("the repeat's other SKU is %+v, want 10 as the fixture left it", got)
	}
	n, at := processed(t, order)
	if n != 1 || !at.Equal(firstAt) {
		t.Errorf("processed_events holds the order %d times at %v, want once at %v", n, at, firstAt)
	}
}

// assertUntouched fails the test unless order is not recorded, and each SKU
// in skus holds its fixture value.
func assertUntouched(t *testing.T, order uuid.UUID, skus map[string]int) {
	t.Helper()
	if n, _ := processed(t, order); n != 0 {
		t.Errorf("processed_events holds the order %d times, want none", n)
	}
	for sku, want := range skus {
		got := readStock(t, sku)
		if got.quantity != want || !got.updatedAt.Equal(fixtureTime) {
			t.Errorf("the stock of %s is %+v, want %d as the fixture left it", sku, got, want)
		}
	}
}

func TestAcceptStoresNothingWhenAWriteFails(t *testing.T) {
	// The lower sku_id is written first and succeeds. The second cannot go
	// below the least integer, so its write fails, and the first goes with
	// it.
	store := openStore(t)
	order := uuid.New()

	_, err := store.Accept(t.Context(), order, []Line{line(failHighSku, 1), line(failLowSku, 1)})
	if err == nil {
		t.Fatal("Accept succeeded, want the failed write's error")
	}
	assertUntouched(t, order, map[string]int{failLowSku: 10, failHighSku: -2147483648})
}

func TestAcceptStoresNothingWhenItTimesOut(t *testing.T) {
	store := openStore(t)
	order := uuid.New()

	// Another transaction holds the SKU's row, so the decrement waits until
	// the context ends.
	_, release := lockStock(t, timeoutSku)
	defer release()

	ctx, cancel := context.WithTimeout(t.Context(), 300*time.Millisecond)
	defer cancel()
	_, err := store.Accept(ctx, order, []Line{line(timeoutSku, 1)})
	if err == nil {
		t.Fatal("Accept succeeded, want the timeout's error")
	}
	release()
	assertUntouched(t, order, map[string]int{timeoutSku: 10})
}

// lockStock locks the stock row of sku in a transaction of its own, and
// returns the transaction's backend pid and a release that rolls it back.
// The release may run more than once.
func lockStock(t *testing.T, sku string) (pid int, release func()) {
	t.Helper()
	tx, err := fixtureDB.BeginTx(t.Context(), nil)
	if err != nil {
		t.Fatal(err)
	}
	if err := tx.QueryRowContext(t.Context(), `SELECT pg_backend_pid()`).Scan(&pid); err != nil {
		tx.Rollback()
		t.Fatal(err)
	}
	if _, err := tx.ExecContext(t.Context(), `SELECT 1 FROM sku_stock WHERE sku_id = $1 FOR UPDATE`, sku); err != nil {
		tx.Rollback()
		t.Fatal(err)
	}
	return pid, func() { _ = tx.Rollback() }
}

func TestAcceptWritesTheSkusInSkuIDOrder(t *testing.T) {
	// The lines arrive with the higher sku_id first. Another transaction
	// holds the lower one's row, so Accept waits on it. Had Accept written
	// in the order of the lines, it would hold the higher one's row while
	// it waits.
	store := openStore(t)
	order := uuid.New()

	holder, release := lockStock(t, orderLowSku)
	defer release()

	done := make(chan error, 1)
	go func() {
		_, err := store.Accept(context.Background(), order, []Line{line(orderHiSku, 1), line(orderLowSku, 1)})
		done <- err
	}()

	// Wait until Accept is blocked by the holder.
	deadline := time.Now().Add(5 * time.Second)
	for {
		var waiting bool
		if err := fixtureDB.QueryRowContext(t.Context(),
			`SELECT EXISTS (SELECT 1 FROM pg_stat_activity WHERE $1 = ANY (pg_blocking_pids(pid)))`, holder).
			Scan(&waiting); err != nil {
			t.Fatal(err)
		}
		if waiting {
			break
		}
		if time.Now().After(deadline) {
			t.Fatal("Accept never waited on the held row")
		}
		time.Sleep(10 * time.Millisecond)
	}

	// The higher one's row is free.
	probe, err := fixtureDB.BeginTx(t.Context(), nil)
	if err != nil {
		t.Fatal(err)
	}
	_, err = probe.ExecContext(t.Context(), `SELECT 1 FROM sku_stock WHERE sku_id = $1 FOR UPDATE NOWAIT`, orderHiSku)
	probe.Rollback()
	if err != nil {
		t.Errorf("the higher sku_id's row is locked while Accept waits on the lower: %v", err)
	}

	release()
	select {
	case err := <-done:
		if err != nil {
			t.Fatalf("Accept: %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("Accept did not finish once the row was released")
	}
	for _, sku := range []string{orderLowSku, orderHiSku} {
		if got := readStock(t, sku).quantity; got != 9 {
			t.Errorf("the stock of %s is %d, want 9", sku, got)
		}
	}
}
