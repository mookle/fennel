package consumer

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"slices"
	"strings"
	"testing"
	"time"

	"github.com/google/uuid"
	amqp "github.com/rabbitmq/amqp091-go"

	"github.com/mookle/fennel/apps/product/internal/inventory"
)

// The values of the order.accepted example in contracts/events.md.
const (
	exampleEventID    = "019e8a3d-2f10-7b84-a3d1-6c9e0f2b5a48"
	exampleOrderID    = "019e8a3d-1c42-7a15-8b3e-4d6f2a9c0e71"
	examplePurchaseID = "019e8a3c-7f14-7b92-8d05-6c1a9e3f2b57"
	exampleSkuID      = "019df244-fa20-72b6-a1cf-300ff7354d1d"
)

// trace records, in order, the calls to a fakeStock and an acknowledger
// that share it.
type trace struct {
	calls []string
}

// acknowledger records what Handle does with a delivery, and the log as it
// stood when Handle acked or rejected it.
type acknowledger struct {
	log     *bytes.Buffer
	trace   *trace
	calls   []string
	logAt   []string
	failing error
	// before, when set, runs at each call before it is recorded.
	before func(call string)
}

func (a *acknowledger) record(call string) error {
	if a.before != nil {
		a.before(call)
	}
	a.calls = append(a.calls, call)
	a.logAt = append(a.logAt, a.log.String())
	if a.trace != nil {
		a.trace.calls = append(a.trace.calls, call)
	}
	return a.failing
}

func (a *acknowledger) Ack(tag uint64, multiple bool) error {
	if multiple {
		return a.record("ack multiple")
	}
	return a.record("ack")
}

func (a *acknowledger) Nack(tag uint64, multiple, requeue bool) error {
	return a.record("nack")
}

func (a *acknowledger) Reject(tag uint64, requeue bool) error {
	if requeue {
		return a.record("reject requeue")
	}
	return a.record("reject")
}

// acceptCall is one call to a fakeStock.
type acceptCall struct {
	orderID  uuid.UUID
	lines    []inventory.Line
	deadline time.Time
	hasLimit bool
	// ctxErr is the context's error when Accept returned.
	ctxErr error
}

// fakeStock stands in for the inventory store. It returns result and err,
// and when release is set it waits for release to close first, having
// closed entered.
type fakeStock struct {
	trace   *trace
	result  inventory.Result
	err     error
	entered chan struct{}
	release chan struct{}
	calls   []acceptCall
}

func (f *fakeStock) Accept(ctx context.Context, orderID uuid.UUID, lines []inventory.Line) (inventory.Result, error) {
	call := acceptCall{orderID: orderID, lines: slices.Clone(lines)}
	call.deadline, call.hasLimit = ctx.Deadline()
	if f.release != nil {
		close(f.entered)
		<-f.release
	}
	call.ctxErr = ctx.Err()
	f.calls = append(f.calls, call)
	if f.trace != nil {
		f.trace.calls = append(f.trace.calls, "accept")
	}
	return f.result, f.err
}

// newTestConsumer returns a consumer that applies messages to stock, finds
// the database reachable, and logs JSON to the returned buffer, as main sets
// up the default logger, with the password "s3cret/pw".
func newTestConsumer(stock Stock) (*Consumer, *bytes.Buffer) {
	var buf bytes.Buffer
	c := New("amqp://product:s3cret%2Fpw@rabbitmq:5672", stock, &fakeDB{}, slog.New(slog.NewJSONHandler(&buf, nil)))
	return c, &buf
}

// logLines decodes each JSON log line in buf.
func logLines(t *testing.T, buf string) []map[string]any {
	t.Helper()
	var lines []map[string]any
	for _, l := range strings.Split(strings.TrimSpace(buf), "\n") {
		if l == "" {
			continue
		}
		var m map[string]any
		if err := json.Unmarshal([]byte(l), &m); err != nil {
			t.Fatalf("log line %q is not JSON: %v", l, err)
		}
		lines = append(lines, m)
	}
	return lines
}

// assertFields fails the test unless line holds each field of want.
func assertFields(t *testing.T, line map[string]any, want map[string]any) {
	t.Helper()
	for k, v := range want {
		if line[k] != v {
			t.Errorf("log field %s = %v, want %v, in %v", k, line[k], v, line)
		}
	}
}

func delivery(a *acknowledger, body string) amqp.Delivery {
	return amqp.Delivery{
		Acknowledger: a,
		DeliveryTag:  7,
		MessageId:    "message-1",
		RoutingKey:   "order.accepted",
		Body:         []byte(body),
	}
}

// infoLine is the line Handle logs for each valid message.
var infoLine = map[string]any{
	"level":       "INFO",
	"msg":         "product: order.accepted",
	"event_id":    exampleEventID,
	"event_type":  "order.accepted",
	"order_id":    exampleOrderID,
	"purchase_id": examplePurchaseID,
}

func TestHandleAppliesAValidMessageAndAcksIt(t *testing.T) {
	tr := &trace{}
	stock := &fakeStock{trace: tr}
	c, buf := newTestConsumer(stock)
	a := &acknowledger{log: buf, trace: tr}

	c.Handle(context.Background(), delivery(a, body(t, nil)))

	lines := logLines(t, buf.String())
	if len(lines) != 1 {
		t.Fatalf("logged %d lines, want 1: %s", len(lines), buf)
	}
	assertFields(t, lines[0], infoLine)

	if len(stock.calls) != 1 {
		t.Fatalf("Accept ran %d times, want once", len(stock.calls))
	}
	call := stock.calls[0]
	if call.orderID != uuid.MustParse(exampleOrderID) {
		t.Errorf("Accept got the order_id %s, want %s", call.orderID, exampleOrderID)
	}
	if want := []inventory.Line{{SkuID: uuid.MustParse(exampleSkuID), Quantity: 1}}; !slices.Equal(call.lines, want) {
		t.Errorf("Accept got the lines %v, want %v", call.lines, want)
	}

	// The ack follows the commit, which Accept's return marks, and the log
	// line, so a message is never acked unlogged or unapplied.
	if want := []string{"accept", "ack"}; !slices.Equal(tr.calls, want) {
		t.Fatalf("calls = %v, want %v", tr.calls, want)
	}
	if !strings.Contains(a.logAt[0], `"order_id":"`+exampleOrderID+`"`) {
		t.Errorf("the message was acked before it was logged; the log then held %q", a.logAt[0])
	}
}

func TestHandlePassesEveryLine(t *testing.T) {
	stock := &fakeStock{}
	c, buf := newTestConsumer(stock)
	a := &acknowledger{log: buf}
	other := "019dfdbc-4f70-7952-bc65-165ee40433e7"

	c.Handle(context.Background(), delivery(a, body(t, func(msg map[string]any) {
		firstLine(msg)["quantity"] = 2147483647
		d := data(msg)
		d["lines"] = append(d["lines"].([]any), map[string]any{"sku_id": other, "quantity": 3})
	})))

	if len(stock.calls) != 1 {
		t.Fatalf("Accept ran %d times, want once; log: %s", len(stock.calls), buf)
	}
	want := []inventory.Line{
		{SkuID: uuid.MustParse(exampleSkuID), Quantity: 2147483647},
		{SkuID: uuid.MustParse(other), Quantity: 3},
	}
	if !slices.Equal(stock.calls[0].lines, want) {
		t.Errorf("Accept got the lines %v, want %v", stock.calls[0].lines, want)
	}
	if !slices.Equal(a.calls, []string{"ack"}) {
		t.Errorf("calls = %v, want one single ack", a.calls)
	}
}

func TestHandleIgnoresTheFieldsProductDoesNotRead(t *testing.T) {
	stock := &fakeStock{}
	c, buf := newTestConsumer(stock)
	a := &acknowledger{log: buf}

	c.Handle(context.Background(), delivery(a, body(t, func(msg map[string]any) {
		d := data(msg)
		delete(d, "shop_id")
		d["accepted_at"] = 5
		d["unknown"] = []any{"x"}
		firstLine(msg)["unknown"] = true
	})))

	if len(stock.calls) != 1 || !slices.Equal(a.calls, []string{"ack"}) {
		t.Errorf("Accept ran %d times and calls = %v, want once and one ack; log: %s", len(stock.calls), a.calls, buf)
	}
}

func TestHandleLogsAnIDThatIsNotAString(t *testing.T) {
	c, buf := newTestConsumer(&fakeStock{})
	a := &acknowledger{log: buf}

	c.Handle(context.Background(), delivery(a, body(t, func(msg map[string]any) { msg["id"] = 42 })))

	lines := logLines(t, buf.String())
	if len(lines) != 1 || lines[0]["event_id"] != "42" || lines[0]["level"] != "INFO" {
		t.Fatalf("log = %s, want one info line with event_id 42", buf)
	}
	if len(a.calls) != 1 || a.calls[0] != "ack" {
		t.Errorf("calls = %v, want one single ack", a.calls)
	}
}

func TestHandleLogsARepeatAndAcksIt(t *testing.T) {
	tr := &trace{}
	stock := &fakeStock{trace: tr, result: inventory.Result{Repeat: true}}
	c, buf := newTestConsumer(stock)
	a := &acknowledger{log: buf, trace: tr}

	c.Handle(context.Background(), delivery(a, body(t, nil)))

	lines := logLines(t, buf.String())
	if len(lines) != 2 {
		t.Fatalf("logged %d lines, want the order.accepted line and one more: %s", len(lines), buf)
	}
	assertFields(t, lines[0], infoLine)
	assertFields(t, lines[1], map[string]any{"level": "INFO", "order_id": exampleOrderID})
	if msg, _ := lines[1]["msg"].(string); !strings.Contains(msg, "already handled") {
		t.Errorf("msg = %q, want it to say the order.accepted is already handled", msg)
	}
	if want := []string{"accept", "ack"}; !slices.Equal(tr.calls, want) {
		t.Errorf("calls = %v, want %v", tr.calls, want)
	}
}

func TestHandleWarnsOfEachSkippedLineAndAcks(t *testing.T) {
	missing := uuid.MustParse("019dfdbc-4f70-75fd-9edf-f8c045786f4a")
	stock := &fakeStock{result: inventory.Result{Skipped: []inventory.Line{{SkuID: missing, Quantity: 4}}}}
	c, buf := newTestConsumer(stock)
	a := &acknowledger{log: buf}

	c.Handle(context.Background(), delivery(a, body(t, nil)))

	lines := logLines(t, buf.String())
	if len(lines) != 2 {
		t.Fatalf("logged %d lines, want the order.accepted line and one warning: %s", len(lines), buf)
	}
	assertFields(t, lines[1], map[string]any{
		"level":    "WARN",
		"order_id": exampleOrderID,
		"sku_id":   missing.String(),
		"quantity": float64(4),
	})
	if !slices.Equal(a.calls, []string{"ack"}) {
		t.Errorf("calls = %v, want one single ack", a.calls)
	}
}

func TestHandleRequeuesAMessageWhoseWriteFails(t *testing.T) {
	tr := &trace{}
	stock := &fakeStock{trace: tr, err: errors.New("inventory: commit: connection reset")}
	c, buf := newTestConsumer(stock)
	a := &acknowledger{log: buf, trace: tr}

	c.Handle(context.Background(), delivery(a, body(t, nil)))

	lines := logLines(t, buf.String())
	if len(lines) != 2 {
		t.Fatalf("logged %d lines, want the order.accepted line and one warning: %s", len(lines), buf)
	}
	assertFields(t, lines[1], map[string]any{"level": "WARN", "order_id": exampleOrderID})
	if r, _ := lines[1]["reason"].(string); !strings.Contains(r, "connection reset") {
		t.Errorf("reason = %q, want the write's error", r)
	}
	if want := []string{"accept", "reject requeue"}; !slices.Equal(tr.calls, want) {
		t.Errorf("calls = %v, want %v", tr.calls, want)
	}
}

func TestHandleGivesTheStockFiveSecondsOfItsOwn(t *testing.T) {
	stock := &fakeStock{}
	c, buf := newTestConsumer(stock)
	a := &acknowledger{log: buf}

	start := time.Now()
	c.Handle(context.Background(), delivery(a, body(t, nil)))
	end := time.Now()

	call := stock.calls[0]
	if !call.hasLimit {
		t.Fatal("Accept's context has no deadline")
	}
	if call.deadline.Before(start.Add(5*time.Second)) || call.deadline.After(end.Add(5*time.Second)) {
		t.Errorf("Accept's deadline is %v after the delivery began, want 5s after Handle began its work",
			call.deadline.Sub(start))
	}
}

func TestHandleRejectsAnInvalidMessage(t *testing.T) {
	// raw is a body as it stands. edit changes the example instead.
	cases := []struct {
		name   string
		raw    string
		edit   func(msg map[string]any)
		reason string
	}{
		{name: "a body that is not JSON", raw: `not json`, reason: "the body is not a JSON envelope"},
		{name: "a body that is a JSON array", raw: `[1, 2]`, reason: "the body is not a JSON envelope"},
		{name: "an empty body", raw: ``, reason: "the body is not a JSON envelope"},
		{name: "no type", edit: func(m map[string]any) { delete(m, "type") }, reason: "the envelope has no type"},
		{name: "a type that is not a string", edit: func(m map[string]any) { m["type"] = 1 }, reason: "the body is not a JSON envelope"},
		{name: "another type", edit: func(m map[string]any) { m["type"] = "purchase.submitted" }, reason: `the envelope type is "purchase.submitted"`},
		{name: "no data", edit: func(m map[string]any) { delete(m, "data") }, reason: "the envelope has no data"},
		{name: "null data", edit: func(m map[string]any) { m["data"] = nil }, reason: "the envelope has no data"},
		{name: "data that is not an object", edit: func(m map[string]any) { m["data"] = "x" }, reason: "the data is not an object"},
		{name: "no order_id", edit: func(m map[string]any) { delete(data(m), "order_id") }, reason: "the data has no order_id"},
		{name: "a null order_id", edit: func(m map[string]any) { data(m)["order_id"] = nil }, reason: "the data has no order_id"},
		{name: "an order_id that is not a string", edit: func(m map[string]any) { data(m)["order_id"] = 5 }, reason: "the data is not an object"},
		{name: "an order_id that is not a UUID", edit: func(m map[string]any) { data(m)["order_id"] = "o" }, reason: `the order_id "o" is not a lowercase UUID`},
		{name: "an order_id in capitals", edit: func(m map[string]any) { data(m)["order_id"] = strings.ToUpper(exampleOrderID) }, reason: "is not a lowercase UUID"},
		{name: "an order_id in braces", edit: func(m map[string]any) { data(m)["order_id"] = "{" + exampleOrderID + "}" }, reason: "is not a lowercase UUID"},
		{name: "an order_id with a urn prefix", edit: func(m map[string]any) { data(m)["order_id"] = "urn:uuid:" + exampleOrderID }, reason: "is not a lowercase UUID"},
		{name: "no purchase_id", edit: func(m map[string]any) { delete(data(m), "purchase_id") }, reason: "the data has no purchase_id"},
		{name: "a purchase_id that is not a string", edit: func(m map[string]any) { data(m)["purchase_id"] = []any{"p"} }, reason: "the data is not an object"},
		{name: "no lines", edit: func(m map[string]any) { delete(data(m), "lines") }, reason: "the data has no lines"},
		{name: "null lines", edit: func(m map[string]any) { data(m)["lines"] = nil }, reason: "the data has no lines"},
		{name: "lines that are not an array", edit: func(m map[string]any) { data(m)["lines"] = map[string]any{} }, reason: "the lines are not an array"},
		{name: "no line", edit: func(m map[string]any) { data(m)["lines"] = []any{} }, reason: "the lines are empty"},
		{name: "a null line", edit: func(m map[string]any) { data(m)["lines"] = []any{nil} }, reason: "line 1 is null"},
		{name: "a line that is not an object", edit: func(m map[string]any) { data(m)["lines"] = []any{"x"} }, reason: "line 1 is not an object"},
		{name: "a line with no sku_id", edit: func(m map[string]any) { delete(firstLine(m), "sku_id") }, reason: "line 1 has no sku_id"},
		{name: "a sku_id that is not a string", edit: func(m map[string]any) { firstLine(m)["sku_id"] = 7 }, reason: "line 1 is not an object"},
		{name: "a sku_id that is not a UUID", edit: func(m map[string]any) { firstLine(m)["sku_id"] = "APN0MTS" }, reason: `line 1 has the sku_id "APN0MTS", which is not a lowercase UUID`},
		{name: "a sku_id in capitals", edit: func(m map[string]any) { firstLine(m)["sku_id"] = strings.ToUpper(exampleSkuID) }, reason: "which is not a lowercase UUID"},
		{name: "a line with no quantity", edit: func(m map[string]any) { delete(firstLine(m), "quantity") }, reason: "line 1 has no quantity"},
		{name: "a null quantity", edit: func(m map[string]any) { firstLine(m)["quantity"] = nil }, reason: "line 1 has no quantity"},
		{name: "a quantity of 0", edit: func(m map[string]any) { firstLine(m)["quantity"] = 0 }, reason: "line 1 has the quantity 0, which is not an integer from 1 to 2147483647"},
		{name: "a quantity below 0", edit: func(m map[string]any) { firstLine(m)["quantity"] = -2 }, reason: "line 1 has the quantity -2"},
		{name: "a quantity past the column's range", edit: func(m map[string]any) { firstLine(m)["quantity"] = 2147483648 }, reason: "line 1 has the quantity 2147483648"},
		{name: "a quantity with a fraction", edit: func(m map[string]any) { firstLine(m)["quantity"] = 1.5 }, reason: "line 1 has the quantity 1.5"},
		{name: "a quantity with a decimal point", edit: func(m map[string]any) { firstLine(m)["quantity"] = json.Number("2.0") }, reason: "line 1 has the quantity 2.0"},
		{name: "a quantity with an exponent", edit: func(m map[string]any) { firstLine(m)["quantity"] = json.Number("1e2") }, reason: "line 1 has the quantity 1e2"},
		{name: "a quantity in a string", edit: func(m map[string]any) { firstLine(m)["quantity"] = "2" }, reason: `line 1 has the quantity "2"`},
		{name: "a second line that is not valid", edit: func(m map[string]any) {
			data(m)["lines"] = append(data(m)["lines"].([]any), map[string]any{"sku_id": "019dfdbc-4f70-7952-bc65-165ee40433e7", "quantity": 0})
		}, reason: "line 2 has the quantity 0"},
		{name: "one sku_id on two lines", edit: func(m map[string]any) {
			data(m)["lines"] = append(data(m)["lines"].([]any), map[string]any{"sku_id": exampleSkuID, "quantity": 2})
		}, reason: "the sku_id " + exampleSkuID + " is on more than one line"},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			stock := &fakeStock{}
			c, buf := newTestConsumer(stock)
			a := &acknowledger{log: buf}

			raw := tc.raw
			if tc.edit != nil {
				raw = body(t, tc.edit)
			}
			c.Handle(context.Background(), delivery(a, raw))

			lines := logLines(t, buf.String())
			if len(lines) != 1 {
				t.Fatalf("logged %d lines, want 1: %s", len(lines), buf)
			}
			if lines[0]["level"] != "WARN" {
				t.Errorf("level = %v, want WARN", lines[0]["level"])
			}
			if r, _ := lines[0]["reason"].(string); !strings.Contains(r, tc.reason) {
				t.Errorf("reason = %q, want it to contain %q", r, tc.reason)
			}
			if lines[0]["message_id"] != "message-1" {
				t.Errorf("message_id = %v, want message-1", lines[0]["message_id"])
			}
			if len(a.calls) != 1 || a.calls[0] != "reject" {
				t.Errorf("calls = %v, want one reject without requeue", a.calls)
			}
			if len(stock.calls) != 0 {
				t.Errorf("Accept ran %d times, want never: the message is not valid", len(stock.calls))
			}
		})
	}
}

func TestHandleLogsAFailedAck(t *testing.T) {
	c, buf := newTestConsumer(&fakeStock{})
	a := &acknowledger{log: buf, failing: errors.New("channel closed, password s3cret/pw")}

	c.Handle(context.Background(), delivery(a, body(t, nil)))

	lines := logLines(t, buf.String())
	if len(lines) != 2 || lines[1]["level"] != "WARN" {
		t.Fatalf("log = %s, want the info line then one warning", buf)
	}
	if strings.Contains(buf.String(), "s3cret") {
		t.Errorf("the log holds the password: %s", buf)
	}
}

// TestConsumeFinishesTheMessageInHandWhenCtxIsDone shows that a shutdown
// does not cancel the work on the message in hand: its transaction runs on,
// and the message is acked.
func TestConsumeFinishesTheMessageInHandWhenCtxIsDone(t *testing.T) {
	stock := &fakeStock{entered: make(chan struct{}), release: make(chan struct{})}
	c, buf := newTestConsumer(stock)
	a := &acknowledger{log: buf}
	deliveries := make(chan amqp.Delivery, 1)
	deliveries <- delivery(a, body(t, nil))
	ctx, cancel := context.WithCancel(context.Background())

	done := make(chan bool)
	go func() { done <- c.consume(ctx, deliveries) }()

	select {
	case <-stock.entered:
	case <-time.After(5 * time.Second):
		t.Fatal("the message never reached the stock")
	}
	cancel()
	close(stock.release)

	select {
	case lost := <-done:
		if lost {
			t.Error("consume reported a lost connection, want a stop")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("consume did not return after ctx was done")
	}
	if err := stock.calls[0].ctxErr; err != nil {
		t.Errorf("the stock's context ended with the shutdown: %v", err)
	}
	if !slices.Equal(a.calls, []string{"ack"}) {
		t.Errorf("calls = %v, want the message in hand acked", a.calls)
	}
}

// TestConsumeStopsTakingMessagesWhenCtxIsDone shows that consume handles
// the deliveries one at a time, and takes no further delivery once ctx is
// done, even when one waits.
func TestConsumeStopsTakingMessagesWhenCtxIsDone(t *testing.T) {
	c, buf := newTestConsumer(&fakeStock{})
	a := &acknowledger{log: buf}
	deliveries := make(chan amqp.Delivery, 2)
	ctx, cancel := context.WithCancel(context.Background())

	deliveries <- delivery(a, body(t, nil))
	done := make(chan bool)
	go func() { done <- c.consume(ctx, deliveries) }()

	// Wait until the first delivery is handled, then stop, then offer a
	// second.
	deadline := time.Now().Add(5 * time.Second)
	for len(deliveries) > 0 && time.Now().Before(deadline) {
		time.Sleep(time.Millisecond)
	}
	cancel()
	select {
	case lost := <-done:
		if lost {
			t.Error("consume reported a lost connection, want a stop")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("consume did not return after ctx was done")
	}
	deliveries <- delivery(a, body(t, nil))

	if len(a.calls) != 1 {
		t.Errorf("calls = %v, want one ack, for the delivery before the stop", a.calls)
	}
}

func TestConsumeTakesNoDeliveryAfterCtxIsDone(t *testing.T) {
	c, buf := newTestConsumer(&fakeStock{})
	a := &acknowledger{log: buf}
	deliveries := make(chan amqp.Delivery, 1)
	deliveries <- delivery(a, body(t, nil))
	ctx, cancel := context.WithCancel(context.Background())
	cancel()

	if lost := c.consume(ctx, deliveries); lost {
		t.Error("consume reported a lost connection, want a stop")
	}
	if len(a.calls) != 0 {
		t.Errorf("calls = %v, want none: the broker requeues the delivery", a.calls)
	}
}

func TestConsumeReportsALostConnection(t *testing.T) {
	c, buf := newTestConsumer(&fakeStock{})
	a := &acknowledger{log: buf}
	deliveries := make(chan amqp.Delivery, 1)
	deliveries <- delivery(a, body(t, nil))
	close(deliveries)

	if lost := c.consume(context.Background(), deliveries); !lost {
		t.Error("consume reported a stop, want a lost connection")
	}
	if len(a.calls) != 1 || a.calls[0] != "ack" {
		t.Errorf("calls = %v, want the delivery before the close acked", a.calls)
	}
}

func TestRedact(t *testing.T) {
	c, _ := newTestConsumer(&fakeStock{})
	got := c.redact(errors.New("dial s3cret/pw and s3cret%2Fpw"))
	if got != "dial [redacted] and [redacted]" {
		t.Errorf("redact = %q", got)
	}

	plain := New("amqp://rabbitmq:5672", &fakeStock{}, &fakeDB{}, slog.Default())
	if got := plain.redact(errors.New("no password here")); got != "no password here" {
		t.Errorf("redact without a password = %q", got)
	}
}

// TestRunLogsOneFailedAttemptPerRunOfFailures runs the consumer against an
// address at which nothing listens, and shows that it logs the first failed
// attempt and not the ones that follow, and stops when ctx is done.
func TestRunLogsOneFailedAttemptPerRunOfFailures(t *testing.T) {
	var buf bytes.Buffer
	// Port 1 on loopback refuses at once on any ordinary host.
	c := New("amqp://product:s3cret@127.0.0.1:1", &fakeStock{}, &fakeDB{}, slog.New(slog.NewJSONHandler(&buf, nil)))
	c.reconnectInterval = 10 * time.Millisecond
	ctx, cancel := context.WithTimeout(context.Background(), 300*time.Millisecond)
	defer cancel()

	start := time.Now()
	c.Run(ctx)
	if time.Since(start) > 2*time.Second {
		t.Errorf("Run took %v to stop after ctx was done", time.Since(start))
	}

	lines := logLines(t, buf.String())
	if len(lines) != 1 {
		t.Fatalf("logged %d lines, want 1: %s", len(lines), buf.String())
	}
	if lines[0]["level"] != "WARN" || !strings.Contains(lines[0]["msg"].(string), "cannot connect to the broker") {
		t.Errorf("log line = %v, want a warning that it cannot connect", lines[0])
	}
	if r, _ := lines[0]["reason"].(string); r == "" {
		t.Error("the warning gives no reason")
	}
	if strings.Contains(buf.String(), "s3cret") {
		t.Errorf("the log holds the password: %s", buf.String())
	}
}
