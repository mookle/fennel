package consumer

import (
	"context"
	"database/sql"
	"fmt"
	"os"
	"slices"
	"testing"

	"github.com/google/uuid"

	"github.com/mookle/fennel/apps/product/internal/inventory"
	"github.com/mookle/fennel/apps/product/internal/pgtest"
)

// These tests run Handle against the inventory store on Postgres. The
// fixture's SKUs, by the test that owns each (testdata/consumer.sql).
const (
	commitSku   = "0195b300-0001-7000-8000-000000000001" // 10
	repeatSku   = "0195b300-0002-7000-8000-000000000002" // 10
	failLowSku  = "0195b300-0003-7000-8000-000000000003" // 10
	failHighSku = "0195b300-0004-7000-8000-000000000004" // the least integer
)

// fixtureDB holds the fixture schema. TestMain opens it, and it stays nil
// when no DSN is set.
var fixtureDB *sql.DB

func TestMain(m *testing.M) {
	os.Exit(run(m))
}

func run(m *testing.M) int {
	db, drop, err := pgtest.Open(context.Background(), "consumer", "testdata/consumer.sql")
	if err != nil {
		fmt.Fprintf(os.Stderr, "consumer: %v\n", err)
		return 1
	}
	defer drop()
	fixtureDB = db
	return m.Run()
}

// openStore writes the fixture, or skips the test when no DSN is set.
func openStore(t *testing.T) *inventory.Store {
	t.Helper()
	if fixtureDB == nil {
		t.Skipf("%s is unset, so there is no database to write", pgtest.DSNEnv)
	}
	return inventory.NewStore(fixtureDB)
}

// orderBody returns the example message with a new order_id, and the given
// lines as its lines, each a sku_id and a quantity.
func orderBody(t *testing.T, orderID string, lines ...any) string {
	t.Helper()
	return body(t, func(msg map[string]any) {
		data(msg)["order_id"] = orderID
		var entries []any
		for i := 0; i < len(lines); i += 2 {
			entries = append(entries, map[string]any{"sku_id": lines[i], "quantity": lines[i+1]})
		}
		data(msg)["lines"] = entries
	})
}

func newOrderID(t *testing.T) string {
	t.Helper()
	id, err := uuid.NewV7()
	if err != nil {
		t.Fatal(err)
	}
	return id.String()
}

func stockOf(t *testing.T, sku string) int {
	t.Helper()
	var q int
	if err := fixtureDB.QueryRowContext(context.Background(),
		`SELECT available_quantity FROM sku_stock WHERE sku_id = $1`, sku).Scan(&q); err != nil {
		t.Fatalf("read the stock of %s: %v", sku, err)
	}
	return q
}

func processedCount(t *testing.T, orderID string) int {
	t.Helper()
	var n int
	if err := fixtureDB.QueryRowContext(context.Background(),
		`SELECT COUNT(*) FROM processed_events WHERE order_id = $1`, orderID).Scan(&n); err != nil {
		t.Fatalf("read processed_events: %v", err)
	}
	return n
}

func TestHandleAcksOnlyOnceTheTransactionCommits(t *testing.T) {
	c, buf := newTestConsumer(openStore(t))
	order := newOrderID(t)

	// At the ack, another connection of the pool must already see the
	// decrement and the order_id, which it can only once they commit.
	var atAck struct {
		stock, processed int
	}
	a := &acknowledger{log: buf, before: func(call string) {
		atAck.stock = stockOf(t, commitSku)
		atAck.processed = processedCount(t, order)
	}}

	c.Handle(context.Background(), delivery(a, orderBody(t, order, commitSku, 3)))

	if !slices.Equal(a.calls, []string{"ack"}) {
		t.Fatalf("calls = %v, want one single ack; log: %s", a.calls, buf)
	}
	if atAck.stock != 7 || atAck.processed != 1 {
		t.Errorf("at the ack another connection saw a stock of %d and %d processed rows, want 7 and 1",
			atAck.stock, atAck.processed)
	}
}

func TestHandleAcksARepeatAndChangesNothing(t *testing.T) {
	c, buf := newTestConsumer(openStore(t))
	order := newOrderID(t)
	first := &acknowledger{log: buf}
	second := &acknowledger{log: buf}

	c.Handle(context.Background(), delivery(first, orderBody(t, order, repeatSku, 2)))
	c.Handle(context.Background(), delivery(second, orderBody(t, order, repeatSku, 4)))

	if !slices.Equal(first.calls, []string{"ack"}) || !slices.Equal(second.calls, []string{"ack"}) {
		t.Fatalf("calls = %v and %v, want one ack each; log: %s", first.calls, second.calls, buf)
	}
	if got := stockOf(t, repeatSku); got != 8 {
		t.Errorf("the stock is %d, want 8, lowered by the first message only", got)
	}
	if n := processedCount(t, order); n != 1 {
		t.Errorf("processed_events holds the order %d times, want once", n)
	}
}

func TestHandleRequeuesAndStoresNothingWhenAWriteFails(t *testing.T) {
	c, buf := newTestConsumer(openStore(t))
	// The database answers, so the failed write goes back to the queue at
	// once.
	c.db = fixtureDB
	order := newOrderID(t)
	a := &acknowledger{log: buf}

	c.Handle(context.Background(), delivery(a, orderBody(t, order, failLowSku, 1, failHighSku, 1)))

	if !slices.Equal(a.calls, []string{"reject requeue"}) {
		t.Fatalf("calls = %v, want one reject with a requeue; log: %s", a.calls, buf)
	}
	if got := stockOf(t, failLowSku); got != 10 {
		t.Errorf("the stock of the line that could be written is %d, want 10, unchanged", got)
	}
	if n := processedCount(t, order); n != 0 {
		t.Errorf("processed_events holds the order %d times, want none", n)
	}
}
