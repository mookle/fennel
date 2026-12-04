defmodule Cart.Checkout do
  @moduledoc """
  The checkout procedure, which submits a Purchase by publishing one
  `purchase.submitted` event.

  At this stage it is a facade. The event's `data` is fixed, the same for
  every checkout, and nothing reads a Cart. The two lines and the shipping
  come from the `SkuBatch` and `ShippingQuote` examples in
  `contracts/product.openapi.yaml`, so the lines belong to two shops. The
  `user_id`, the delivery address and the quantities are fixed values that
  satisfy the schema in `contracts/events.md`. The envelope `id` is fixed
  too. `order` dedupes on `purchase_id`, not on the envelope `id`.
  """

  # The fixed ids. Both are lowercase UUIDv7 strings (ADR-0024).
  @purchase_id "019e8a3c-7f14-7b92-8d05-6c1a9e3f2b57"
  @event_id "019e8a3c-8a61-7c3d-9e47-5b2f0a1c6d98"

  @exchange "fennel.events"
  @type_name "purchase.submitted"

  @doc "The purchase id that checkout returns and publishes."
  def purchase_id, do: @purchase_id

  @doc "The exchange that checkout publishes to."
  def exchange, do: @exchange

  @doc """
  Publishes `purchase.submitted` and waits for the broker's confirm.

  Returns `{:ok, purchase_id}` once the broker confirms the message, and
  `{:error, reason}` from `Cart.Broker.publish/5` otherwise.
  """
  @spec submit() :: {:ok, String.t()} | {:error, term()}
  def submit do
    event = purchase_submitted(DateTime.utc_now())

    case Cart.Broker.publish(
           @exchange,
           event.type,
           Cart.Event.encode(event),
           Cart.Event.properties(event)
         ) do
      :ok -> {:ok, @purchase_id}
      {:error, reason} -> {:error, reason}
    end
  end

  @doc "The `purchase.submitted` event, as it occurred at `occurred_at`."
  @spec purchase_submitted(DateTime.t()) :: Cart.Event.t()
  def purchase_submitted(occurred_at) do
    %Cart.Event{
      id: @event_id,
      type: @type_name,
      occurred_at: occurred_at,
      version: 1,
      data: data()
    }
  end

  defp data do
    %{
      purchase_id: @purchase_id,
      user_id: "user_1",
      delivery_address: %{
        name: "Ada Lovelace",
        line1: "12 Fennel Street",
        city: "London",
        postcode: "N1 9GU",
        country_id: "GB"
      },
      shipping: %{
        currency: "GBP",
        total: "3.9500",
        lines: [
          %{sku_id: "019df244-fa20-72b6-a1cf-300ff7354d1d", cost: "3.9500"},
          %{sku_id: "019dfdbc-4f70-7952-bc65-165ee40433e7", cost: "0.0000"}
        ]
      },
      lines: [
        %{
          sku_id: "019df244-fa20-72b6-a1cf-300ff7354d1d",
          shop_id: "shop_42",
          sku_code: "APN0MTS",
          name: "A Pretty necklace",
          description: "Hand-made silver pendant on a fine chain.",
          unit_price: "24.0000",
          currency: "GBP",
          quantity: 1
        },
        %{
          sku_id: "019dfdbc-4f70-7952-bc65-165ee40433e7",
          shop_id: "shop_7",
          sku_code: "BWS0",
          name: "Beeswax Wrap Set",
          unit_price: "12.5000",
          currency: "GBP",
          quantity: 2
        }
      ]
    }
  end
end
