package consumer

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"log/slog"
	"strings"
	"testing"
	"time"

	amqp "github.com/rabbitmq/amqp091-go"
)

// acknowledger records what Handle does with a delivery, and the log as it
// stood when Handle acked or rejected it.
type acknowledger struct {
	log     *bytes.Buffer
	calls   []string
	logAt   []string
	failing error
}

func (a *acknowledger) record(call string) error {
	a.calls = append(a.calls, call)
	a.logAt = append(a.logAt, a.log.String())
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

// newTestConsumer returns a consumer that logs JSON to the returned buffer,
// as main sets up the default logger, with the password "s3cret/pw".
func newTestConsumer() (*Consumer, *bytes.Buffer) {
	var buf bytes.Buffer
	c := New("amqp://product:s3cret%2Fpw@rabbitmq:5672", slog.New(slog.NewJSONHandler(&buf, nil)))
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

func delivery(a *acknowledger, body string) amqp.Delivery {
	return amqp.Delivery{
		Acknowledger: a,
		DeliveryTag:  7,
		MessageId:    "message-1",
		RoutingKey:   "order.accepted",
		Body:         []byte(body),
	}
}

const validBody = `{
	"id": "019df244-fa20-7a3b-9f5c-b359929d74e1",
	"type": "order.accepted",
	"occurred_at": "2026-07-22T10:20:30Z",
	"version": 1,
	"data": {
		"order_id": "019df245-0000-7000-8000-000000000001",
		"purchase_id": "019df244-fa20-7a3b-9f5c-000000000002",
		"shop_id": "shop_42",
		"accepted_at": "2026-07-22T10:20:31Z",
		"lines": [{"sku_id": "019df244-fa20-72b6-a1cf-300ff7354d1d", "quantity": 2}]
	}
}`

func TestHandleLogsAndAcksAValidMessage(t *testing.T) {
	c, buf := newTestConsumer()
	a := &acknowledger{log: buf}

	c.Handle(delivery(a, validBody))

	lines := logLines(t, buf.String())
	if len(lines) != 1 {
		t.Fatalf("logged %d lines, want 1: %s", len(lines), buf)
	}
	want := map[string]any{
		"level":       "INFO",
		"event_id":    "019df244-fa20-7a3b-9f5c-b359929d74e1",
		"event_type":  "order.accepted",
		"order_id":    "019df245-0000-7000-8000-000000000001",
		"purchase_id": "019df244-fa20-7a3b-9f5c-000000000002",
	}
	for k, v := range want {
		if lines[0][k] != v {
			t.Errorf("log field %s = %v, want %v", k, lines[0][k], v)
		}
	}

	if len(a.calls) != 1 || a.calls[0] != "ack" {
		t.Fatalf("calls = %v, want one single ack", a.calls)
	}
	// The ack follows the log line, so a message is never acked unlogged.
	if !strings.Contains(a.logAt[0], `"order_id":"019df245-0000-7000-8000-000000000001"`) {
		t.Errorf("the message was acked before it was logged; the log then held %q", a.logAt[0])
	}
}

func TestHandleLogsAnIDThatIsNotAString(t *testing.T) {
	c, buf := newTestConsumer()
	a := &acknowledger{log: buf}

	c.Handle(delivery(a, `{"id": 42, "type": "order.accepted", "data": {"order_id": "o", "purchase_id": "p"}}`))

	lines := logLines(t, buf.String())
	if len(lines) != 1 || lines[0]["event_id"] != "42" || lines[0]["level"] != "INFO" {
		t.Fatalf("log = %s, want one info line with event_id 42", buf)
	}
	if len(a.calls) != 1 || a.calls[0] != "ack" {
		t.Errorf("calls = %v, want one single ack", a.calls)
	}
}

func TestHandleRejectsAnInvalidMessage(t *testing.T) {
	cases := []struct {
		name   string
		body   string
		reason string
	}{
		{"a body that is not JSON", `not json`, "the body is not a JSON envelope"},
		{"a body that is a JSON array", `[1, 2]`, "the body is not a JSON envelope"},
		{"an empty body", ``, "the body is not a JSON envelope"},
		{"no type", `{"id": "x", "data": {"order_id": "o", "purchase_id": "p"}}`, "the envelope has no type"},
		{"a type that is not a string", `{"type": 1, "data": {"order_id": "o", "purchase_id": "p"}}`, "the body is not a JSON envelope"},
		{"another type", `{"type": "purchase.submitted", "data": {"order_id": "o", "purchase_id": "p"}}`, `the envelope type is "purchase.submitted"`},
		{"no data", `{"type": "order.accepted"}`, "the envelope has no data"},
		{"null data", `{"type": "order.accepted", "data": null}`, "the envelope has no data"},
		{"data that is not an object", `{"type": "order.accepted", "data": "x"}`, "the data is not an object"},
		{"no order_id", `{"type": "order.accepted", "data": {"purchase_id": "p"}}`, "the data has no order_id"},
		{"a null order_id", `{"type": "order.accepted", "data": {"order_id": null, "purchase_id": "p"}}`, "the data has no order_id"},
		{"an order_id that is not a string", `{"type": "order.accepted", "data": {"order_id": 5, "purchase_id": "p"}}`, "the data is not an object"},
		{"no purchase_id", `{"type": "order.accepted", "data": {"order_id": "o"}}`, "the data has no purchase_id"},
		{"a purchase_id that is not a string", `{"type": "order.accepted", "data": {"order_id": "o", "purchase_id": ["p"]}}`, "the data is not an object"},
	}

	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			c, buf := newTestConsumer()
			a := &acknowledger{log: buf}

			c.Handle(delivery(a, tc.body))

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
		})
	}
}

func TestHandleLogsAFailedAck(t *testing.T) {
	c, buf := newTestConsumer()
	a := &acknowledger{log: buf, failing: errors.New("channel closed, password s3cret/pw")}

	c.Handle(delivery(a, validBody))

	lines := logLines(t, buf.String())
	if len(lines) != 2 || lines[1]["level"] != "WARN" {
		t.Fatalf("log = %s, want the info line then one warning", buf)
	}
	if strings.Contains(buf.String(), "s3cret") {
		t.Errorf("the log holds the password: %s", buf)
	}
}

// TestConsumeStopsTakingMessagesWhenCtxIsDone shows that consume handles
// the deliveries one at a time, and takes no further delivery once ctx is
// done, even when one waits.
func TestConsumeStopsTakingMessagesWhenCtxIsDone(t *testing.T) {
	c, buf := newTestConsumer()
	a := &acknowledger{log: buf}
	deliveries := make(chan amqp.Delivery, 2)
	ctx, cancel := context.WithCancel(context.Background())

	deliveries <- delivery(a, validBody)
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
	deliveries <- delivery(a, validBody)

	if len(a.calls) != 1 {
		t.Errorf("calls = %v, want one ack, for the delivery before the stop", a.calls)
	}
}

func TestConsumeTakesNoDeliveryAfterCtxIsDone(t *testing.T) {
	c, buf := newTestConsumer()
	a := &acknowledger{log: buf}
	deliveries := make(chan amqp.Delivery, 1)
	deliveries <- delivery(a, validBody)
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
	c, buf := newTestConsumer()
	a := &acknowledger{log: buf}
	deliveries := make(chan amqp.Delivery, 1)
	deliveries <- delivery(a, validBody)
	close(deliveries)

	if lost := c.consume(context.Background(), deliveries); !lost {
		t.Error("consume reported a stop, want a lost connection")
	}
	if len(a.calls) != 1 || a.calls[0] != "ack" {
		t.Errorf("calls = %v, want the delivery before the close acked", a.calls)
	}
}

func TestRedact(t *testing.T) {
	c, _ := newTestConsumer()
	got := c.redact(errors.New("dial s3cret/pw and s3cret%2Fpw"))
	if got != "dial [redacted] and [redacted]" {
		t.Errorf("redact = %q", got)
	}

	plain := New("amqp://rabbitmq:5672", slog.Default())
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
	c := New("amqp://product:s3cret@127.0.0.1:1", slog.New(slog.NewJSONHandler(&buf, nil)))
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
