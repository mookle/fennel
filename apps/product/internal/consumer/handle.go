package consumer

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"time"

	"github.com/google/uuid"
	amqp "github.com/rabbitmq/amqp091-go"

	"github.com/mookle/fennel/apps/product/internal/inventory"
)

// handleTimeout bounds the work on one message. Handle does not take the
// consumer's context, so a shutdown does not cancel a transaction midway,
// and the bound keeps the message in hand inside the shutdown budget of
// 8 seconds (cmd/product).
const handleTimeout = 5 * time.Second

// Stock applies an accepted Order to the stock. *inventory.Store is one.
type Stock interface {
	Accept(ctx context.Context, orderID uuid.UUID, lines []inventory.Line) (inventory.Result, error)
}

// message is a valid order.accepted message: what Handle logs, and what it
// passes to Stock.
type message struct {
	eventID    string
	eventType  string
	orderID    uuid.UUID
	purchaseID string
	lines      []inventory.Line
}

// Handle handles one delivery from the queue. Handle never needs a broker: a
// test passes a Delivery whose Acknowledger it controls.
//
//   - A valid order.accepted message is logged at info level and applied to
//     the stock, and acked once the transaction commits. A repeat of an
//     order_id changes nothing and is logged as already handled, and a line
//     whose SKU does not exist is skipped with a warning. Both are acked.
//   - A valid message whose transaction fails, or takes longer than
//     handleTimeout, changes nothing. Handle logs it at warning level and
//     rejects it with a requeue, so the broker delivers it again until the
//     delivery limit dead-letters it.
//   - Any other message is logged at warning level and rejected without
//     requeue, so the broker dead-letters it (contracts/events.md).
func (c *Consumer) Handle(d amqp.Delivery) {
	msg, err := parse(d.Body)
	if err != nil {
		c.log.Warn("product: rejected a message that is not a valid order.accepted event",
			"reason", err.Error(),
			"message_id", d.MessageId,
			"routing_key", d.RoutingKey,
		)
		if err := d.Reject(false); err != nil {
			c.log.Warn("product: could not reject the message, so the broker delivers it again",
				"reason", c.redact(err), "message_id", d.MessageId)
		}
		return
	}

	orderID := msg.orderID.String()
	c.log.Info("product: order.accepted",
		"event_id", msg.eventID,
		"event_type", msg.eventType,
		"order_id", orderID,
		"purchase_id", msg.purchaseID,
	)

	ctx, cancel := context.WithTimeout(context.Background(), handleTimeout)
	defer cancel()
	result, err := c.stock.Accept(ctx, msg.orderID, msg.lines)
	if err != nil {
		c.log.Warn("product: could not apply an order.accepted to the stock, so it goes back to the queue",
			"reason", c.redact(err), "order_id", orderID)
		if err := d.Reject(true); err != nil {
			c.log.Warn("product: could not requeue the message, so the broker delivers it again",
				"reason", c.redact(err), "order_id", orderID)
		}
		return
	}

	if result.Repeat {
		c.log.Info("product: order.accepted already handled, so the stock is unchanged",
			"order_id", orderID)
	}
	for _, l := range result.Skipped {
		c.log.Warn("product: skipped a line of an order.accepted, because its SKU does not exist",
			"order_id", orderID,
			"sku_id", l.SkuID.String(),
			"quantity", l.Quantity,
		)
	}
	if err := d.Ack(false); err != nil {
		c.log.Warn("product: could not ack the message, so the broker delivers it again",
			"reason", c.redact(err), "order_id", orderID)
	}
}

// parse decodes a body into a valid order.accepted message. It returns an
// error that names the first check the body fails, unless the body is a
// JSON envelope whose type is order.accepted, and whose data holds a
// lowercase UUID order_id, a string purchase_id, and one or more lines,
// each with a lowercase UUID sku_id that no other line holds and an integer
// quantity from 1 to the largest the stock column holds.
func parse(body []byte) (message, error) {
	var env envelope
	if err := json.Unmarshal(body, &env); err != nil {
		return message{}, fmt.Errorf("the body is not a JSON envelope: %w", err)
	}
	if env.Type == nil {
		return message{}, errors.New("the envelope has no type")
	}
	if *env.Type != orderAcceptedType {
		return message{}, fmt.Errorf("the envelope type is %q, want %q", *env.Type, orderAcceptedType)
	}

	var payload orderAccepted
	if absent(env.Data) {
		return message{}, errors.New("the envelope has no data")
	}
	if err := json.Unmarshal(env.Data, &payload); err != nil {
		return message{}, fmt.Errorf("the data is not an object with a string order_id and a string purchase_id: %w", err)
	}
	if payload.OrderID == nil {
		return message{}, errors.New("the data has no order_id")
	}
	orderID, ok := lowercaseUUID(*payload.OrderID)
	if !ok {
		return message{}, fmt.Errorf("the order_id %q is not a lowercase UUID", *payload.OrderID)
	}
	if payload.PurchaseID == nil {
		return message{}, errors.New("the data has no purchase_id")
	}
	lines, err := parseLines(payload.Lines)
	if err != nil {
		return message{}, err
	}

	return message{
		eventID:    eventID(env.ID),
		eventType:  *env.Type,
		orderID:    orderID,
		purchaseID: *payload.PurchaseID,
		lines:      lines,
	}, nil
}

// parseLines decodes data.lines. The lines are numbered from 1 in an error.
func parseLines(raw json.RawMessage) ([]inventory.Line, error) {
	if absent(raw) {
		return nil, errors.New("the data has no lines")
	}
	var entries []json.RawMessage
	if err := json.Unmarshal(raw, &entries); err != nil {
		return nil, fmt.Errorf("the lines are not an array: %w", err)
	}
	if len(entries) == 0 {
		return nil, errors.New("the lines are empty")
	}

	lines := make([]inventory.Line, len(entries))
	for i, entry := range entries {
		n := i + 1
		var l orderAcceptedLine
		if absent(entry) {
			return nil, fmt.Errorf("line %d is null", n)
		}
		if err := json.Unmarshal(entry, &l); err != nil {
			return nil, fmt.Errorf("line %d is not an object with a string sku_id: %w", n, err)
		}
		if l.SkuID == nil {
			return nil, fmt.Errorf("line %d has no sku_id", n)
		}
		skuID, ok := lowercaseUUID(*l.SkuID)
		if !ok {
			return nil, fmt.Errorf("line %d has the sku_id %q, which is not a lowercase UUID", n, *l.SkuID)
		}
		if absent(l.Quantity) {
			return nil, fmt.Errorf("line %d has no quantity", n)
		}
		// ParseInt takes only the digits of an integer, so a fraction, an
		// exponent or a string fails, as does a value the column cannot
		// hold.
		q, err := strconv.ParseInt(string(l.Quantity), 10, 32)
		if err != nil || q < 1 {
			return nil, fmt.Errorf("line %d has the quantity %s, which is not an integer from 1 to 2147483647", n, l.Quantity)
		}
		lines[i] = inventory.Line{SkuID: skuID, Quantity: int32(q)}
	}

	seen := make(map[uuid.UUID]bool, len(lines))
	for _, l := range lines {
		if seen[l.SkuID] {
			return nil, fmt.Errorf("the sku_id %s is on more than one line", l.SkuID)
		}
		seen[l.SkuID] = true
	}
	return lines, nil
}

// absent says whether a raw field was absent or null.
func absent(raw json.RawMessage) bool {
	return len(raw) == 0 || string(raw) == "null"
}

// lowercaseUUID parses s, and reports whether it is a UUID in its canonical
// lowercase form, the form every id takes on the wire (ADR-0024).
func lowercaseUUID(s string) (uuid.UUID, bool) {
	id, err := uuid.Parse(s)
	if err != nil || id.String() != s {
		return uuid.UUID{}, false
	}
	return id, true
}

// eventID renders the envelope id for the log. A valid message needs no id,
// so the id is the string when it is one, its JSON text when it is another
// value, and empty when it is absent.
func eventID(raw json.RawMessage) string {
	var s string
	if err := json.Unmarshal(raw, &s); err == nil {
		return s
	}
	return string(raw)
}
