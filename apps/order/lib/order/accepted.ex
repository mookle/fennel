defmodule Order.Accepted do
  @moduledoc """
  Publishes `order.accepted` to `fennel.events`, one message for each Order
  of a Purchase whose status is `accepted`.

  Each message is built from what `order` stored: the Order's `id`,
  `purchase_id` and `shop_id`, one line for each of its OrderSkus, and the
  time on its `accepted` row as both `data.accepted_at` and the envelope's
  `occurred_at`. Only the envelope `id` is new on each publish, so a second
  publish for an Order carries the same `data` and `occurred_at` as the
  first, and `product` dedupes it on `order_id`.

  `Order.Consumer` calls `publish/3` for each `purchase.submitted` it
  consumes, a redelivery included, and acks the message only once this
  returns `:ok`.
  """

  alias Order.Orders

  @exchange "fennel.events"
  @type_name "order.accepted"

  @doc "The exchange that `publish/3` publishes to."
  def exchange, do: @exchange

  @doc """
  Publishes the `order.accepted` of each accepted Order of `purchase_id`
  through the `Order.Publisher` named `publisher`, all in one request, and
  waits for the broker's confirm of them all.

  Returns `:ok` once the broker confirms every message, or at once when the
  Purchase has no accepted Order. Returns `{:error, reason}` from
  `Order.Publisher.publish/4` otherwise.
  """
  @spec publish(GenServer.server(), Ecto.UUID.t(), keyword()) :: :ok | {:error, term()}
  def publish(publisher, purchase_id, opts \\ []) do
    publish_events(publisher, events(purchase_id), opts)
  end

  @doc """
  Publishes `events`, as `events/1` returns them, as `publish/3` does, and
  reads nothing from the database. `Order.Consumer` reads the events first,
  so that it can tell a failed read from a failed publish.
  """
  @spec publish_events(GenServer.server(), [Order.Event.t()], keyword()) ::
          :ok | {:error, term()}
  def publish_events(publisher, events, opts \\ []) do
    case events do
      [] ->
        :ok

      events ->
        messages =
          for event <- events do
            {event.type, Order.Event.encode(event), Order.Event.properties(event)}
          end

        Order.Publisher.publish(publisher, @exchange, messages, opts)
    end
  end

  @doc """
  The `order.accepted` events of `purchase_id`: one for each of its Orders
  whose latest status is `accepted`, each with a new envelope `id`.
  """
  @spec events(Ecto.UUID.t()) :: [Order.Event.t()]
  def events(purchase_id) do
    for {order, %{status: :accepted, created_at: accepted_at}} <- Orders.of_purchase(purchase_id) do
      %Order.Event{
        id: UUIDv7.generate(),
        type: @type_name,
        occurred_at: accepted_at,
        version: 1,
        data: %{
          order_id: order.id,
          purchase_id: order.purchase_id,
          shop_id: order.shop_id,
          accepted_at: DateTime.to_iso8601(accepted_at),
          lines: Enum.map(order.skus, &%{sku_id: &1.sku_id, quantity: &1.quantity})
        }
      }
    end
  end
end
