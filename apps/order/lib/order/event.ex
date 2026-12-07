defmodule Order.Event do
  @moduledoc """
  The envelope every event shares, as `contracts/events.md` defines it.

  `order` defines the struct on its own, and no library shares it with
  `cart` (ADR-0014).

  An event `order` publishes holds a `DateTime` in `occurred_at`. An event
  `decode/1` reads from the broker holds each field as the JSON carried it,
  so `occurred_at` is a string there, and a field the body lacks is `nil`.
  """

  @enforce_keys [:id, :type, :occurred_at, :version, :data]
  defstruct @enforce_keys

  @type t :: %__MODULE__{
          id: term(),
          type: term(),
          occurred_at: DateTime.t() | term(),
          version: term(),
          data: term()
        }

  @doc "The JSON body of the message."
  @spec encode(t()) :: String.t()
  def encode(%__MODULE__{occurred_at: %DateTime{}} = event) do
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

  @doc """
  Reads a message body as an envelope.

  Returns `{:error, reason}` when the body is not JSON, or is JSON but not an
  object. It checks no field: the caller decides what it needs.
  """
  @spec decode(binary()) :: {:ok, t()} | {:error, String.t()}
  def decode(body) when is_binary(body) do
    case JSON.decode(body) do
      {:ok, %{} = map} ->
        {:ok,
         %__MODULE__{
           id: map["id"],
           type: map["type"],
           occurred_at: map["occurred_at"],
           version: map["version"],
           data: map["data"]
         }}

      {:ok, _other} ->
        {:error, "the body is JSON but not an object"}

      {:error, _reason} ->
        {:error, "the body is not JSON"}
    end
  end
end
