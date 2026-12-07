defmodule Order.Accepted do
  @moduledoc """
  Publishes `order.accepted`, one message per accepted Order, to
  `fennel.events`.

  At this stage it is a facade. Whatever lines the Purchase holds, it
  publishes two fixed messages, one for each shop of the fixed Purchase that
  `cart` publishes. Each copies the `purchase_id` it is given, so a reader can
  follow a Purchase through, and stamps the time it publishes. Every other
  field is fixed, the same on every publish.

  `Order.Consumer` calls `publish/3` for each `purchase.submitted` it
  consumes, and acks the message only once this returns `:ok`.
  """

  @exchange "fennel.events"
  @type_name "order.accepted"

  # The fixed Orders, one per shop of cart's fixed Purchase, with the lines
  # and quantities of that Purchase. Each holds its own order_id and its own
  # envelope id, both lowercase UUIDv7 strings (ADR-0024), the same on every
  # publish.
  #
  # Roadmap item 27 removes these literals, once order splits the Purchase it
  # receives into its own Orders.
  @orders [
    %{
      event_id: "019e8a3d-2f10-7b84-a3d1-6c9e0f2b5a48",
      order_id: "019e8a3d-1c42-7a15-8b3e-4d6f2a9c0e71",
      shop_id: "shop_42",
      lines: [%{sku_id: "019df244-fa20-72b6-a1cf-300ff7354d1d", quantity: 1}]
    },
    %{
      event_id: "019e8a3d-2f11-7c95-b4e2-7d0f1a3c6b59",
      order_id: "019e8a3d-1c43-7d2b-9a6c-5e8f1b3d7a20",
      shop_id: "shop_7",
      lines: [%{sku_id: "019dfdbc-4f70-7952-bc65-165ee40433e7", quantity: 2}]
    }
  ]

  @doc "The exchange that `publish/3` publishes to."
  def exchange, do: @exchange

  @doc """
  Publishes the `order.accepted` events for `purchase_id` through the
  `Order.Publisher` named `publisher`, and waits for the broker's confirm of
  them all.

  Returns `:ok` once the broker confirms every message, and `{:error, reason}`
  from `Order.Publisher.publish/4` otherwise.
  """
  @spec publish(GenServer.server(), String.t(), keyword()) :: :ok | {:error, term()}
  def publish(publisher, purchase_id, opts \\ []) do
    messages =
      for event <- events(purchase_id, DateTime.utc_now()) do
        {event.type, Order.Event.encode(event), Order.Event.properties(event)}
      end

    Order.Publisher.publish(publisher, @exchange, messages, opts)
  end

  @doc """
  The `order.accepted` events for `purchase_id`, accepted and occurred at
  `now`.
  """
  @spec events(String.t(), DateTime.t()) :: [Order.Event.t()]
  def events(purchase_id, now) do
    for order <- @orders do
      %Order.Event{
        id: order.event_id,
        type: @type_name,
        occurred_at: now,
        version: 1,
        data: %{
          order_id: order.order_id,
          purchase_id: purchase_id,
          shop_id: order.shop_id,
          accepted_at: DateTime.to_iso8601(now),
          lines: order.lines
        }
      }
    end
  end
end
