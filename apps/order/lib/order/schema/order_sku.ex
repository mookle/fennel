defmodule Order.Schema.OrderSku do
  @moduledoc """
  An OrderSku: an immutable snapshot of one line of an Order, as the Purchase
  carried it (ADR-0004). It has no status, and nothing changes it.

  `unit_price` and `line_shipping_cost` are both in `currency` (ADR-0017).
  """

  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key false
  schema "order_skus" do
    field(:order_id, Ecto.UUID, primary_key: true)
    field(:sku_id, Ecto.UUID, primary_key: true)
    field(:sku_code, :string)
    field(:name, :string)
    field(:description, :string)
    field(:unit_price, :decimal)
    field(:currency, :string)
    field(:quantity, :integer)
    field(:line_shipping_cost, :decimal)
    field(:created_at, :utc_datetime_usec)
  end
end
