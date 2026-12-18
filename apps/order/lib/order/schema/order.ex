defmodule Order.Schema.Order do
  @moduledoc """
  An Order: the part of a Purchase that one shop is asked to fulfil, and the
  unit of obligation that `order` owns (`docs/services/order.md`).

  The row is insert-only. It holds no status; the latest row of its
  `Order.Schema.OrderStatusHistory` is its status. `delivery_address` is a
  snapshot of the Purchase's address, with the keys the Purchase carried.
  """

  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:id, Ecto.UUID, autogenerate: false}
  schema "orders" do
    field(:purchase_id, Ecto.UUID)
    field(:user_id, :string)
    field(:shop_id, :string)
    field(:delivery_address, :map)
    field(:created_at, :utc_datetime_usec)

    has_many(:skus, Order.Schema.OrderSku, foreign_key: :order_id, references: :id)
  end
end
