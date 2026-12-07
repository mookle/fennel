package consumer

import "encoding/json"

// orderAcceptedType is the envelope type, and the routing key, of the event
// that order publishes when a shop accepts an Order (contracts/events.md).
const orderAcceptedType = "order.accepted"

// envelope is product's own view of the event envelope (ADR-0014). It names
// only the fields product reads. A pointer field is nil when the field is
// absent or null, so the handler can tell a missing field from an empty one.
type envelope struct {
	ID   json.RawMessage `json:"id"`
	Type *string         `json:"type"`
	Data json.RawMessage `json:"data"`
}

// orderAccepted is product's own view of the order.accepted payload. It
// names only the fields product reads for now. The stock decrement adds the
// lines.
type orderAccepted struct {
	OrderID    *string `json:"order_id"`
	PurchaseID *string `json:"purchase_id"`
}
