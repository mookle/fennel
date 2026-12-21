-- The order.accepted events product has handled, so a repeat changes no
-- stock (contracts/events.md, "Delivery semantics").

-- +goose Up

-- One row for each Order whose order.accepted product has applied to the
-- stock. The consumer inserts the order_id in the transaction that
-- decrements the stock, so the row exists exactly when the decrement
-- committed. It is a bookkeeping table, so it keeps its natural key, the
-- order_id that order mints (ADR-0024). A row is never updated, so it has
-- no updated_at.
CREATE TABLE processed_events (
    order_id     UUID PRIMARY KEY,
    processed_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- +goose Down

DROP TABLE processed_events;
