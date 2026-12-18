defmodule Order.Schema.OrderStatusHistory do
  @moduledoc """
  One status an Order took, as a fact (ADR-0019). The latest row of an Order
  is its status.

  Only `Order.Transition` writes these rows.
  """

  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:id, Ecto.UUID, autogenerate: false}
  schema "order_status_history" do
    field(:order_id, Ecto.UUID)
    field(:status, Ecto.Enum, values: [:placed, :accepted, :rejected, :cancelled])
    field(:reason, :string)
    field(:created_at, :utc_datetime_usec)
  end

  @type status :: :placed | :accepted | :rejected | :cancelled
end
