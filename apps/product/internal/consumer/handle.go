package consumer

import (
	"encoding/json"
	"errors"
	"fmt"

	amqp "github.com/rabbitmq/amqp091-go"
)

// Handle handles one delivery from the queue. A valid order.accepted message
// is logged at info level and then acked. Any other message is logged at
// warning level and rejected without requeue, so the broker dead-letters it
// (contracts/events.md). Handle never needs a broker: a test passes a
// Delivery whose Acknowledger it controls.
//
// For now product only logs the event. The stock decrement goes here, before
// the ack.
func (c *Consumer) Handle(d amqp.Delivery) {
	env, payload, err := parse(d.Body)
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

	c.log.Info("product: order.accepted",
		"event_id", eventID(env.ID),
		"event_type", *env.Type,
		"order_id", *payload.OrderID,
		"purchase_id", *payload.PurchaseID,
	)
	if err := d.Ack(false); err != nil {
		c.log.Warn("product: could not ack the message, so the broker delivers it again",
			"reason", c.redact(err), "order_id", *payload.OrderID)
	}
}

// parse decodes a body into the envelope and the order.accepted payload. It
// returns an error, which says what is wrong, unless the body is a JSON
// envelope whose type is order.accepted and whose data holds a string
// order_id and a string purchase_id.
func parse(body []byte) (envelope, orderAccepted, error) {
	var env envelope
	if err := json.Unmarshal(body, &env); err != nil {
		return envelope{}, orderAccepted{}, fmt.Errorf("the body is not a JSON envelope: %w", err)
	}
	if env.Type == nil {
		return envelope{}, orderAccepted{}, errors.New("the envelope has no type")
	}
	if *env.Type != orderAcceptedType {
		return envelope{}, orderAccepted{}, fmt.Errorf("the envelope type is %q, want %q", *env.Type, orderAcceptedType)
	}

	var payload orderAccepted
	if len(env.Data) == 0 || string(env.Data) == "null" {
		return envelope{}, orderAccepted{}, errors.New("the envelope has no data")
	}
	if err := json.Unmarshal(env.Data, &payload); err != nil {
		return envelope{}, orderAccepted{}, fmt.Errorf("the data is not an object with a string order_id and a string purchase_id: %w", err)
	}
	if payload.OrderID == nil {
		return envelope{}, orderAccepted{}, errors.New("the data has no order_id")
	}
	if payload.PurchaseID == nil {
		return envelope{}, orderAccepted{}, errors.New("the data has no purchase_id")
	}
	return env, payload, nil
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
