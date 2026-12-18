defmodule Order.Schema.ProcessedEvent do
  @moduledoc """
  A Purchase that `order` has handled: the dedupe ledger of
  `purchase.submitted`, keyed by `purchase_id` (ADR-0006).
  """

  use Ecto.Schema

  @type t :: %__MODULE__{}

  @primary_key {:purchase_id, Ecto.UUID, autogenerate: false}
  schema "processed_events" do
    field(:processed_at, :utc_datetime_usec)
  end
end
