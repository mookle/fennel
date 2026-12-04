defmodule Cart.Event do
  @moduledoc """
  The envelope every event shares, as `contracts/events.md` defines it.

  `cart` defines the struct on its own, and no library shares it with
  `order` (ADR-0014).
  """

  @enforce_keys [:id, :type, :occurred_at, :version, :data]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          id: String.t(),
          type: String.t(),
          occurred_at: DateTime.t(),
          version: pos_integer(),
          data: map()
        }

  @doc "The JSON body of the message."
  @spec encode(t()) :: String.t()
  def encode(%__MODULE__{} = event) do
    JSON.encode!(%{
      id: event.id,
      type: event.type,
      occurred_at: DateTime.to_iso8601(event.occurred_at),
      version: event.version,
      data: event.data
    })
  end

  @doc """
  The AMQP properties of the message: persistent, JSON, with the event type
  as its `type` and the envelope `id` as its `message_id`.
  """
  @spec properties(t()) :: keyword()
  def properties(%__MODULE__{} = event) do
    [
      persistent: true,
      content_type: "application/json",
      type: event.type,
      message_id: event.id
    ]
  end
end
