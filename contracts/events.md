# Async event contracts

Two events cross a boundary in this build. RabbitMQ carries both (ADR-0006).

| Event | Producer | Consumer | Boundary |
|---|---|---|---|
| `purchase.submitted` | `cart` | `order` | intent to obligation (ADR-0013) |
| `order.accepted` | `order` | `product` | commitment to stock (ADR-0005) |

Every event goes to one durable `topic` exchange, `fennel.events`, with the event name as its routing key. Each consumer of an event has its own durable quorum queue, named `<consumer>.<event>` and bound to `fennel.events` with the event's routing key: `order.purchase.submitted` and `product.order.accepted`. The broker loads this topology at start from `rabbitmq/definitions.json`.

`placed` is an order state, not an event. Nothing consumes one, so `order` emits none. A fuller build emits several order lifecycle events, each with more than one consumer, for example comms, analytics and seller dashboards.

## Delivery semantics

- **At-least-once.** A producer must not lose an event on crash. Use publisher confirms and durable queues (RabbitMQ quorum queues). The checkout procedure gates its success response on the confirm for the `purchase.submitted` publish.
- **Idempotent consumers.** `order` dedupes `purchase.submitted` on `purchase_id`. `product` dedupes `order.accepted` on `order_id`. Both persist the processed identifiers. `product` ignores a repeat. `order` creates nothing for a repeated Purchase, and publishes the `order.accepted` of its accepted Orders again rather than ignore it. Otherwise an `order.accepted` whose publish failed after its Orders were stored would be lost for good, because the requeued Purchase would meet the dedupe. `product`'s dedupe makes the second publish safe. The shop split and the stock decrement must both be safe to receive twice.
- **Dead-lettering.** Each service queue has its own dead-letter queue, named `<queue>.dead-letter`, and fed through the direct exchange `fennel.dead-letter` with the service queue's name as the routing key. A consumer rejects a message it cannot handle, such as a malformed one, without requeue, so the broker dead-letters it rather than dropping it. A message delivered more than 20 times is dead-lettered as well. Dead-lettering is at-least-once, so a message is not lost on its way to the dead-letter queue. Nothing consumes the dead-letter queues; an operator inspects them in the management UI.
- **Ordering** is not required. Each event is self-contained. `order.accepted` for an order can only follow the `purchase.submitted` that created that order.

## Shared envelope

Every message shares this envelope. The `type` field selects the payload schema.

```json
{
  "id": "019df244-fa20-7a3b-9f5c-b359929d74e1",
  "type": "purchase.submitted",
  "occurred_at": "2026-07-22T10:20:30Z",
  "version": 1,
  "data": { }
}
```

Each service defines the envelope struct on its own, and no library shares it (ADR-0014). Each side owns its own view of the wire format. This document is the shared truth.

Every amount below is a decimal string at scale 4, never a JSON number, and it always sits beside an ISO-4217 `currency` (ADR-0017). A producer pads to exactly four decimal places.

Every id a service mints, including the envelope `id`, is a UUIDv7 carried as a plain lowercase UUID string (ADR-0024). `shop_id` and `user_id` stay opaque strings with no constrained shape.

## Payload schemas

### `purchase.submitted`

The boundary artefact between intent (Purchase) and obligation (Order). See ADR-0013 and ADR-0011. The checkout procedure in `cart` emits **one message per Purchase**, which is the buyer's single submission across one or more shops. The message carries the customer-facing **`purchase_id`** that `cart` mints.

This is a "fat" event. It carries everything `order` needs to create the orders without a question to anyone, including the crystallised line snapshots (ADR-0004), each tagged with its `shop_id`. `order` fans the Purchase out into one Order per shop and mints each `order_id` itself. The event never carries an `order_id`.

Submission is producer-agnostic. A future flow, for example a custom build order, may publish the event without a cart.

- **Routing key:** `purchase.submitted`
- **Producer:** `cart`, checkout procedure (step 5)
- **Consumer:** `order` (shop split, order creation)

The model puts the payment method selection on the cart, but the event does **not** carry it. Nothing consumes it while payment is out of scope (ADR-0001). `payment_method_ref` is where it reattaches.

#### `data` schema

```json
{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "type": "object",
  "required": ["purchase_id", "user_id", "delivery_address", "shipping", "lines"],
  "properties": {
    "purchase_id":        { "type": "string", "format": "uuid", "description": "minted by cart. The customer-facing reference, and the dedupe key for the consumer" },
    "user_id":            { "type": "string" },
    "delivery_address": {
      "type": "object",
      "required": ["line1", "city", "country_id"],
      "properties": {
        "name":       { "type": "string" },
        "line1":      { "type": "string" },
        "line2":      { "type": "string" },
        "city":       { "type": "string" },
        "postcode":   { "type": "string" },
        "country_id": { "type": "string" },
        "region_id":  { "type": "string" }
      }
    },
    "shipping": {
      "type": "object",
      "required": ["currency", "total", "lines"],
      "properties": {
        "currency": { "type": "string", "pattern": "^[A-Z]{3}$" },
        "total":    { "type": "string", "description": "decimal string, scale 4" },
        "lines": {
          "type": "array",
          "items": {
            "type": "object",
            "required": ["sku_id", "cost"],
            "properties": {
              "sku_id": { "type": "string", "format": "uuid" },
              "cost":   { "type": "string" }
            }
          }
        }
      }
    },
    "lines": {
      "type": "array",
      "minItems": 1,
      "description": "all lines across every shop. order groups them by shop_id",
      "items": {
        "type": "object",
        "required": ["sku_id", "shop_id", "sku_code", "name", "unit_price", "currency", "quantity"],
        "properties": {
          "sku_id":         { "type": "string", "format": "uuid" },
          "shop_id":        { "type": "string", "description": "the shop split key. order creates one Order per distinct value" },
          "sku_code":       { "type": "string" },
          "name":           { "type": "string" },
          "description":    { "type": "string" },
          "unit_price":     { "type": "string", "description": "decimal string, scale 4" },
          "currency":       { "type": "string", "pattern": "^[A-Z]{3}$" },
          "quantity":       { "type": "integer", "minimum": 1 }
        }
      }
    }
  }
}
```

#### Example

One complete message, with lines from two shops.

```json
{
  "id": "019e8a3c-8a61-7c3d-9e47-5b2f0a1c6d98",
  "type": "purchase.submitted",
  "occurred_at": "2026-07-22T10:20:30Z",
  "version": 1,
  "data": {
    "purchase_id": "019e8a3c-7f14-7b92-8d05-6c1a9e3f2b57",
    "user_id": "user_1",
    "delivery_address": {
      "name": "Ada Lovelace",
      "line1": "12 Fennel Street",
      "city": "London",
      "postcode": "N1 9GU",
      "country_id": "GB"
    },
    "shipping": {
      "currency": "GBP",
      "total": "3.9500",
      "lines": [
        { "sku_id": "019df244-fa20-72b6-a1cf-300ff7354d1d", "cost": "3.9500" },
        { "sku_id": "019dfdbc-4f70-7952-bc65-165ee40433e7", "cost": "0.0000" }
      ]
    },
    "lines": [
      {
        "sku_id": "019df244-fa20-72b6-a1cf-300ff7354d1d",
        "shop_id": "shop_42",
        "sku_code": "APN0MTS",
        "name": "A Pretty necklace",
        "description": "Hand-made silver pendant on a fine chain.",
        "unit_price": "24.0000",
        "currency": "GBP",
        "quantity": 1
      },
      {
        "sku_id": "019dfdbc-4f70-7952-bc65-165ee40433e7",
        "shop_id": "shop_7",
        "sku_code": "BWS0",
        "name": "Beeswax Wrap Set",
        "unit_price": "12.5000",
        "currency": "GBP",
        "quantity": 2
      }
    ]
  }
}
```

#### Consumer behaviour (`order`)

1. Check the message: a JSON envelope with `type` `purchase.submitted`, and `data` that satisfies the schema above and the checks in `apps/order/README.md`. Reject a message that fails without requeue, so the broker dead-letters it.
2. In one transaction, record `purchase_id` in `processed_events`. If the row is there already, the Purchase is a repeat: store nothing, and go to step 3. Otherwise group `lines` by `shop_id`, and for each group generate an `order_id` and create the `Order` with its `purchase_id`, its `OrderSku` snapshots, its address and a `placed` status. Either every row commits or none does.
3. Run the acceptance policy on each Order of the Purchase that is still `placed`, each in a transaction of its own (ADR-0016). This accepts the Orders a crash left `placed` as well.
4. Publish one `order.accepted` for each Order of the Purchase that is `accepted`, a repeat's included, built from the stored rows.
5. Ack once the broker confirms every publish. When a publish fails, reject the message with a requeue, so the broker delivers it again. When a read or a write of steps 2 to 4 fails, check the database straight away. When it answers, reject the message with a requeue. When it does not answer within 2 seconds, it is unreachable: hold the message, neither acked nor rejected, take no other message, and check the database again 2 seconds after each check ends. Once a check succeeds, reject the message with a requeue and carry on. On SIGTERM, end the wait at once and requeue the message. An outage then costs a message one delivery, not the 20 after which the broker dead-letters it.

### `order.accepted`

The commitment fact: a shop has agreed to fulfil an order. `order` emits **one message per accepted Order**, and `product` consumes it to decrement stock (ADR-0005).

Placement is a buyer fact and carries no commitment. Acceptance is a seller fact and does carry one. Stock moves here, not at placement (ADR-0005). In this build the acceptance policy accepts automatically, so the transition follows creation at once. The event name still states the rule that holds when acceptance becomes a real decision.

Acceptance is also the seam where the deferred onward process reattaches. Invoicing, payment and dispatch all hang off it (ADR-0016).

- **Routing key:** `order.accepted`
- **Producer:** `order`, on the transition from `placed` to `accepted`
- **Consumer:** `product` (stock decrement)

#### `data` schema

```json
{
  "$schema": "https://json-schema.org/draft/2020-12/schema",
  "type": "object",
  "required": ["order_id", "purchase_id", "shop_id", "accepted_at", "lines"],
  "properties": {
    "order_id":    { "type": "string", "format": "uuid", "description": "minted by order. The dedupe key for the consumer" },
    "purchase_id": { "type": "string", "format": "uuid", "description": "a back-reference to the Purchase in cart. Opaque to product" },
    "shop_id":     { "type": "string" },
    "accepted_at": { "type": "string", "format": "date-time" },
    "lines": {
      "type": "array",
      "minItems": 1,
      "description": "one entry per OrderSku. product decrements available_quantity by quantity for each sku_id",
      "items": {
        "type": "object",
        "required": ["sku_id", "quantity"],
        "properties": {
          "sku_id":   { "type": "string", "format": "uuid" },
          "quantity": { "type": "integer", "minimum": 1 }
        }
      }
    }
  }
}
```

The payload carries only what the consumer needs. `product` decrements stock. It has no use for the prices, the names or the address. It either owns those already, or it has no business to see them.

#### Example

One complete message, for the `shop_42` Order of the `purchase.submitted` example above.

```json
{
  "id": "019e8a3d-2f10-7b84-a3d1-6c9e0f2b5a48",
  "type": "order.accepted",
  "occurred_at": "2026-07-22T10:20:31Z",
  "version": 1,
  "data": {
    "order_id": "019e8a3d-1c42-7a15-8b3e-4d6f2a9c0e71",
    "purchase_id": "019e8a3c-7f14-7b92-8d05-6c1a9e3f2b57",
    "shop_id": "shop_42",
    "accepted_at": "2026-07-22T10:20:31Z",
    "lines": [
      { "sku_id": "019df244-fa20-72b6-a1cf-300ff7354d1d", "quantity": 1 }
    ]
  }
}
```

#### Consumer behaviour (`product`)

1. Check the message. `product` makes these checks in this order, and stops at the first that fails:
   1. The body is a JSON envelope whose `type` is the string `order.accepted`.
   2. `data` is present, and is an object. Its `order_id` and `purchase_id`, where present, are strings.
   3. `data.order_id` is present, and is a UUID in its hyphenated lowercase form, as in the example above. Capitals, braces and a `urn:uuid:` prefix fail. The UUID version is not checked.
   4. `data.purchase_id` is present.
   5. `data.lines` is present, is an array, and has at least one entry.
   6. Each entry of `lines`, from the first, is an object whose `sku_id` is present and is a UUID in its hyphenated lowercase form, and whose `quantity` is present and is an integer from 1 to 2147483647, the range of the stock column. The `quantity` is a bare JSON number with no decimal point and no exponent, so `2.0`, `1e2` and `"2"` fail.
   7. No `sku_id` appears on more than one line.

   A field whose value is `null` counts as absent. `product` checks nothing else. It checks only the fields it reads, so it ignores `id`, `occurred_at`, `version`, `shop_id`, `accepted_at`, the format of `purchase_id` and any unknown key. Checks 3, 6 and 7 are stricter than the schema above. Reject a message that fails without requeue, so the broker dead-letters it.
2. In one transaction, record `order_id` in `processed_events`. If the row is there already, the Order is a repeat: store nothing, and go to step 4.
3. In the same transaction, decrement `sku_stock.available_quantity` by `quantity` for each line. When the SKU has no `sku_stock` row, create one at minus `quantity`. When the SKU does not exist, skip the line with a warning, and decrement the other lines. Either every row commits or none does.
4. Ack once the transaction commits, a repeat's included. When a write fails, check the database straight away. When it answers, reject the message with a requeue, so the broker delivers it again. When it does not answer within 2 seconds, it is unreachable: hold the message, neither acked nor rejected, take no other message, and check the database again 2 seconds after each check ends. Once a check succeeds, reject the message with a requeue and carry on. On SIGTERM, end the wait at once and requeue the message. An outage then costs a message one delivery, not the 20 after which the broker dead-letters it.

The decrement is unconditional. There is no reservation and no hold, so stock can go negative when two checkouts compete for the last unit. This build accepts the oversell (ADR-0005). The stored stock keeps its value below zero, so the oversell stays on record, and `GET /v1/skus:batchGet` reports such an SKU's `available_quantity` as 0.

