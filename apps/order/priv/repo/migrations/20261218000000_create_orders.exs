defmodule Order.Repo.Migrations.CreateOrders do
  use Ecto.Migration

  # The Orders that order creates from each Purchase, their OrderSku
  # snapshots, their status history, and the dedupe ledger of the Purchases
  # it has handled (docs/services/order.md, "Model").
  #
  # order supplies every timestamp in application code. Each column keeps
  # DEFAULT now() for seed data and direct SQL, as each id keeps DEFAULT
  # uuidv7() (ADR-0024).

  def up do
    # One Order for each shop of a Purchase. The row is insert-only: its
    # status lives in order_status_history, so the row never changes and
    # carries no updated_at. order generates the id, a UUIDv7 (ADR-0024).
    # delivery_address is a snapshot of the Purchase's address as jsonb,
    # holding the keys the Purchase carried, and nothing queries inside it.
    # The unique constraint holds the rule of one Order per shop per Purchase
    # (ADR-0011).
    execute """
    CREATE TABLE orders (
        id               UUID PRIMARY KEY DEFAULT uuidv7(),
        purchase_id      UUID NOT NULL,
        user_id          TEXT NOT NULL,
        shop_id          TEXT NOT NULL,
        delivery_address JSONB NOT NULL,
        created_at       TIMESTAMPTZ NOT NULL DEFAULT now(),
        UNIQUE (purchase_id, shop_id)
    )
    """

    # The OrderSku snapshots: an immutable copy of each line of the Order's
    # shop, as the Purchase carried it (ADR-0004), so the table is
    # insert-only and carries no updated_at. The key is the natural one, the
    # Order and the SKU, because a Purchase holds each SKU at most once
    # (ADR-0024). sku_id is the source reference and no foreign key, since
    # the SKU lives in product's database (ADR-0002). Both amounts are in
    # currency (ADR-0017).
    execute """
    CREATE TABLE order_skus (
        order_id           UUID NOT NULL REFERENCES orders (id),
        sku_id             UUID NOT NULL,
        sku_code           TEXT NOT NULL,
        name               TEXT NOT NULL,
        description        TEXT,
        unit_price         NUMERIC(15,4) NOT NULL,
        currency           TEXT NOT NULL,
        quantity           INTEGER NOT NULL CHECK (quantity >= 1),
        line_shipping_cost NUMERIC(15,4) NOT NULL,
        created_at         TIMESTAMPTZ NOT NULL DEFAULT now(),
        PRIMARY KEY (order_id, sku_id)
    )
    """

    # Each status an Order takes, as a fact: a change is a new row, and the
    # latest row is the Order's status (ADR-0019). A status can recur across
    # Orders and a row carries a reason, so the key is a UUIDv7 of the row's
    # own rather than the Order and the status. The index answers "the
    # statuses of this Order".
    execute """
    CREATE TABLE order_status_history (
        id         UUID PRIMARY KEY DEFAULT uuidv7(),
        order_id   UUID NOT NULL REFERENCES orders (id),
        status     TEXT NOT NULL CHECK (status IN ('placed', 'accepted', 'rejected', 'cancelled')),
        reason     TEXT,
        created_at TIMESTAMPTZ NOT NULL DEFAULT now()
    )
    """

    execute "CREATE INDEX order_status_history_order_id_idx ON order_status_history (order_id)"

    # The dedupe ledger of purchase.submitted. The key is the purchase_id, so
    # a redelivery of a Purchase conflicts with its row and creates no Order
    # twice (ADR-0006). It is bookkeeping rather than an entity, so its key
    # is the natural one.
    execute """
    CREATE TABLE processed_events (
        purchase_id  UUID PRIMARY KEY,
        processed_at TIMESTAMPTZ NOT NULL DEFAULT now()
    )
    """
  end

  def down do
    execute "DROP TABLE processed_events"
    execute "DROP TABLE order_status_history"
    execute "DROP TABLE order_skus"
    execute "DROP TABLE orders"
  end
end
