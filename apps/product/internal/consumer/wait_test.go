package consumer

import (
	"context"
	"errors"
	"io"
	"log/slog"
	"slices"
	"strings"
	"testing"
	"time"

	amqp "github.com/rabbitmq/amqp091-go"
)

// These tests cover what Handle does when a write fails: it checks the
// database, and waits for it when the check fails.

// checkCall is one check of a fakeDB.
type checkCall struct {
	start, end time.Time
	deadline   time.Time
	hasLimit   bool
	err        error
}

// fakeDB stands in for the database check. Check n, counted from 1, returns
// the result of onCheck when it is set, and otherwise errs[n-1], or nil past
// the end of errs. onCheck runs on Handle's goroutine.
type fakeDB struct {
	trace   *trace
	errs    []error
	onCheck func(ctx context.Context, n int) error
	calls   []checkCall
}

func (f *fakeDB) PingContext(ctx context.Context) error {
	call := checkCall{start: time.Now()}
	call.deadline, call.hasLimit = ctx.Deadline()
	n := len(f.calls) + 1
	switch {
	case f.onCheck != nil:
		call.err = f.onCheck(ctx, n)
	case n <= len(f.errs):
		call.err = f.errs[n-1]
	}
	call.end = time.Now()
	f.calls = append(f.calls, call)
	if f.trace != nil {
		f.trace.calls = append(f.trace.calls, "check")
	}
	return call.err
}

var errUnreachable = errors.New("dial tcp: lookup product-db: no such host")

// waitingConsumer returns a consumer whose writes fail, whose database check
// is db, and whose pause between checks is interval.
func waitingConsumer(t *testing.T, tr *trace, db *fakeDB, interval time.Duration) (*Consumer, *fakeStock, *acknowledger) {
	t.Helper()
	stock := &fakeStock{trace: tr, err: errors.New("inventory: begin: connection refused")}
	c, buf := newTestConsumer(stock)
	db.trace = tr
	c.db = db
	c.checkInterval = interval
	return c, stock, &acknowledger{log: buf, trace: tr}
}

func TestNewChecksTheDatabaseEveryTwoSecondsForTwoSecondsAtMost(t *testing.T) {
	c, _ := newTestConsumer(&fakeStock{})
	if c.checkInterval != 2*time.Second || c.checkTimeout != 2*time.Second {
		t.Errorf("the check interval is %v and the check timeout %v, want 2s and 2s", c.checkInterval, c.checkTimeout)
	}
}

// Outcome 5.
func TestHandleRequeuesAtOnceWhenAWriteFailsAndTheDatabaseAnswers(t *testing.T) {
	tr := &trace{}
	db := &fakeDB{}
	c, _, a := waitingConsumer(t, tr, db, time.Hour)

	start := time.Now()
	c.Handle(context.Background(), delivery(a, body(t, nil)))
	if took := time.Since(start); took > time.Second {
		t.Errorf("Handle took %v, want the requeue at once", took)
	}

	if want := []string{"accept", "check", "reject requeue"}; !slices.Equal(tr.calls, want) {
		t.Errorf("calls = %v, want %v", tr.calls, want)
	}
	lines := logLines(t, a.log.String())
	if len(lines) != 2 {
		t.Fatalf("logged %d lines, want the order.accepted line and one warning: %s", len(lines), a.log)
	}
	assertFields(t, lines[1], map[string]any{"level": "WARN", "order_id": exampleOrderID})
	if r, _ := lines[1]["reason"].(string); !strings.Contains(r, "connection refused") {
		t.Errorf("reason = %q, want the write's error", r)
	}
}

// Outcomes 1, 2, 3 and 7.
func TestHandleWaitsForAnUnreachableDatabaseBeforeItRequeues(t *testing.T) {
	tr := &trace{}
	const interval = 30 * time.Millisecond
	// The check straight after the write fails, as do two in the wait, and
	// the third in the wait succeeds.
	db := &fakeDB{}
	c, _, a := waitingConsumer(t, tr, db, interval)
	var heldAt []int
	db.onCheck = func(ctx context.Context, n int) error {
		heldAt = append(heldAt, len(a.calls))
		if n <= 3 {
			return errUnreachable
		}
		return nil
	}

	c.Handle(context.Background(), delivery(a, body(t, nil)))

	// Outcome 1: no ack and no reject until the wait ends.
	for i, n := range heldAt {
		if n != 0 {
			t.Errorf("by check %d the message was acked or rejected: %v", i+1, a.calls)
		}
	}
	// Outcome 3: a successful check requeues the message.
	if want := []string{"accept", "check", "check", "check", "check", "reject requeue"}; !slices.Equal(tr.calls, want) {
		t.Fatalf("calls = %v, want %v", tr.calls, want)
	}
	// Outcome 2: a pause of the interval between one check and the next, and
	// each check bounded by the check timeout.
	for i := 1; i < len(db.calls); i++ {
		if gap := db.calls[i].start.Sub(db.calls[i-1].end); gap < interval {
			t.Errorf("check %d began %v after check %d ended, want %v at least", i+1, gap, i, interval)
		}
		if gap := db.calls[i].start.Sub(db.calls[i-1].end); gap > interval+time.Second {
			t.Errorf("check %d began %v after check %d ended, want about %v", i+1, gap, i, interval)
		}
	}
	for i, call := range db.calls {
		if !call.hasLimit || call.deadline.Before(call.start.Add(2*time.Second-100*time.Millisecond)) ||
			call.deadline.After(call.start.Add(2*time.Second)) {
			t.Errorf("check %d has the deadline %v after its start, want 2s", i+1, call.deadline.Sub(call.start))
		}
	}

	// Outcome 7: one warning at the start, one info line at the end, and
	// nothing for the failed checks between them.
	lines := logLines(t, a.log.String())
	if len(lines) != 3 {
		t.Fatalf("logged %d lines, want the order.accepted line, the start and the end of the wait: %s", len(lines), a.log)
	}
	assertFields(t, lines[0], infoLine)
	assertFields(t, lines[1], map[string]any{"level": "WARN", "order_id": exampleOrderID})
	if r, _ := lines[1]["reason"].(string); !strings.Contains(r, "no such host") {
		t.Errorf("reason = %q, want the failed check's error", r)
	}
	if msg, _ := lines[1]["msg"].(string); !strings.Contains(msg, "waits for the database") {
		t.Errorf("msg = %q, want it to say product waits for the database", msg)
	}
	assertFields(t, lines[2], map[string]any{"level": "INFO", "order_id": exampleOrderID})
	if msg, _ := lines[2]["msg"].(string); !strings.Contains(msg, "database is back") {
		t.Errorf("msg = %q, want it to say the database is back", msg)
	}
	// The end is logged before the requeue.
	if !strings.Contains(a.logAt[0], "database is back") {
		t.Errorf("the message was requeued before the end of the wait was logged; the log then held %q", a.logAt[0])
	}
}

// Outcome 2: the consumer handles no other message during the wait, and
// Outcome 3: it handles the next once the wait ends.
func TestConsumeHandlesNoOtherMessageDuringTheWait(t *testing.T) {
	tr := &trace{}
	db := &fakeDB{}
	c, stock, first := waitingConsumer(t, tr, db, 10*time.Millisecond)
	second := &acknowledger{log: first.log}
	var during [][2]int
	db.onCheck = func(ctx context.Context, n int) error {
		during = append(during, [2]int{len(stock.calls), len(second.calls)})
		if n <= 3 {
			return errUnreachable
		}
		// The database is back, so the next write succeeds.
		stock.err = nil
		return nil
	}
	deliveries := make(chan amqp.Delivery, 2)
	deliveries <- delivery(first, body(t, nil))
	deliveries <- delivery(second, body(t, nil))
	close(deliveries)

	if lost := c.consume(context.Background(), deliveries); !lost {
		t.Error("consume reported a stop, want a lost connection")
	}

	for i, d := range during {
		if d != [2]int{1, 0} {
			t.Errorf("at check %d the stock had %d writes and the second message %d acks or rejects, want 1 and 0", i+1, d[0], d[1])
		}
	}
	if !slices.Equal(first.calls, []string{"reject requeue"}) || !slices.Equal(second.calls, []string{"ack"}) {
		t.Errorf("the first message got %v and the second %v, want a requeue and an ack", first.calls, second.calls)
	}
}

// Outcome 6: SIGTERM ends the wait at once, during a pause.
func TestHandleEndsTheWaitWhenCtxEndsDuringAPause(t *testing.T) {
	tr := &trace{}
	db := &fakeDB{errs: []error{errUnreachable}}
	c, _, a := waitingConsumer(t, tr, db, time.Hour)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()

	waiting := make(chan struct{})
	c.log = slog.New(slog.NewJSONHandler(&signalWriter{w: a.log, needle: "waits for the database", seen: waiting}, nil))

	done := make(chan struct{})
	go func() {
		defer close(done)
		c.Handle(ctx, delivery(a, body(t, nil)))
	}()
	select {
	case <-waiting:
	case <-time.After(5 * time.Second):
		t.Fatal("the wait never began")
	}

	cancel()
	endsAtOnce(t, done)
	if want := []string{"accept", "check", "reject requeue"}; !slices.Equal(tr.calls, want) {
		t.Errorf("calls = %v, want %v", tr.calls, want)
	}
	lines := logLines(t, a.log.String())
	if len(lines) != 3 || lines[2]["level"] != "INFO" || !strings.Contains(lines[2]["msg"].(string), "shutdown") {
		t.Errorf("log = %s, want the order.accepted line, the start of the wait, and an info line for the shutdown", a.log)
	}
}

// Outcome 6: SIGTERM ends the wait at once, midway through a check.
func TestHandleEndsTheWaitWhenCtxEndsDuringACheck(t *testing.T) {
	tr := &trace{}
	db := &fakeDB{}
	c, _, a := waitingConsumer(t, tr, db, time.Millisecond)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	inCheck := make(chan struct{})
	db.onCheck = func(cctx context.Context, n int) error {
		if n == 1 {
			return errUnreachable
		}
		// A database that hangs, until the check's context ends.
		if n == 2 {
			close(inCheck)
		}
		<-cctx.Done()
		return cctx.Err()
	}

	done := make(chan struct{})
	go func() {
		defer close(done)
		c.Handle(ctx, delivery(a, body(t, nil)))
	}()
	select {
	case <-inCheck:
	case <-time.After(5 * time.Second):
		t.Fatal("the wait never began a second check")
	}

	cancel()
	endsAtOnce(t, done)
	if want := []string{"accept", "check", "check", "reject requeue"}; !slices.Equal(tr.calls, want) {
		t.Errorf("calls = %v, want %v", tr.calls, want)
	}
	if !errors.Is(db.calls[1].err, context.Canceled) {
		t.Errorf("the second check ended with %v, want the shutdown's cancellation", db.calls[1].err)
	}
}

// Outcome 6: a write that fails after SIGTERM leads to no wait.
func TestHandleDoesNotWaitWhenCtxHasEndedBeforeTheWriteFails(t *testing.T) {
	tr := &trace{}
	db := &fakeDB{errs: []error{errUnreachable}}
	c, _, a := waitingConsumer(t, tr, db, time.Hour)
	ctx, cancel := context.WithCancel(context.Background())
	cancel()

	c.Handle(ctx, delivery(a, body(t, nil)))

	if want := []string{"accept", "reject requeue"}; !slices.Equal(tr.calls, want) {
		t.Errorf("calls = %v, want %v", tr.calls, want)
	}
	if strings.Contains(a.log.String(), "waits for the database") {
		t.Errorf("the log reports a wait: %s", a.log)
	}
}

// Outcome 6: a shutdown that cuts short the check straight after the write
// leads to no wait.
func TestHandleDoesNotWaitWhenCtxEndsDuringTheFirstCheck(t *testing.T) {
	tr := &trace{}
	db := &fakeDB{}
	c, _, a := waitingConsumer(t, tr, db, time.Hour)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	db.onCheck = func(cctx context.Context, n int) error {
		cancel()
		return cctx.Err()
	}

	c.Handle(ctx, delivery(a, body(t, nil)))

	if want := []string{"accept", "check", "reject requeue"}; !slices.Equal(tr.calls, want) {
		t.Errorf("calls = %v, want %v", tr.calls, want)
	}
	if strings.Contains(a.log.String(), "waits for the database") {
		t.Errorf("the log reports a wait: %s", a.log)
	}
}

// signalWriter writes to w, and closes seen at the first write that holds
// needle.
type signalWriter struct {
	w      io.Writer
	needle string
	seen   chan struct{}
	closed bool
}

func (s *signalWriter) Write(p []byte) (int, error) {
	n, err := s.w.Write(p)
	if !s.closed && strings.Contains(string(p), s.needle) {
		s.closed = true
		close(s.seen)
	}
	return n, err
}

// endsAtOnce fails the test unless done closes within half a second.
func endsAtOnce(t *testing.T, done <-chan struct{}) {
	t.Helper()
	select {
	case <-done:
	case <-time.After(500 * time.Millisecond):
		t.Fatal("Handle did not return at once after ctx ended")
	}
}
