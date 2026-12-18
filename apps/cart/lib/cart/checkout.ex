defmodule Cart.Checkout do
  @moduledoc """
  The checkout procedure, which submits a Cart as a Purchase by publishing one
  `purchase.submitted` event.

  `Cart.UserCart` runs `submit/2` inside the Cart's process, as one call, so
  the lines it reads are the lines it submits. The procedure:

    1. Resolves every line of the Cart with one call to `GET /skus:batchGet`
       on `product`, through `Cart.ProductClient`.
    2. Checks that `product`'s answer is usable, that `product` knows every
       SKU, that the SKUs carry one currency, and that `product` reports
       enough stock of each SKU for its line. There is no hold on the stock
       (ADR-0005).
    3. Generates a `purchase_id` and an envelope `id`, both UUIDv7.
    4. Publishes the event, with a copy of each line from the one answer of
       `product` (ADR-0004), and waits for the broker's confirm through
       `Cart.Broker`.

  Each line of the event takes its `sku_id` and `quantity` from the Cart, and
  every other field from `product`'s entry for the SKU. The `shop_id` that
  the Cart stores is for the client's view of the Cart, and checkout does not
  read it. The shipping is zero, in the lines' one currency, until checkout
  gets a shipping quote from `product` (roadmap item 34). The delivery address
  is a fixed placeholder until the buyer can set one (roadmap item 39).

  This build keeps no Purchase: it exists only as its event, until `cart`
  persists it and deletes the Cart in one transaction (roadmap item 32).
  """

  @exchange "fennel.events"
  @type_name "purchase.submitted"

  # A placeholder, the same for every checkout, until the buyer can set the
  # delivery address on the Cart (roadmap item 39).
  @delivery_address %{
    name: "Ada Lovelace",
    line1: "12 Fennel Street",
    city: "London",
    postcode: "N1 9GU",
    country_id: "GB"
  }

  # The shipping cost of every line, and so the total, until checkout gets a
  # shipping quote from product (roadmap item 34).
  @zero "0.0000"

  @typedoc "Why a checkout failed. The Cart is unchanged after each."
  @type error ::
          :product_unavailable
          | :product_bad_response
          | {:unknown_sku, [String.t()]}
          | :mixed_currency
          | {:insufficient_stock, [String.t()]}
          | :broker_unavailable

  @doc """
  Submits the lines of the Cart of `user_id` as a Purchase.

  Returns `{:ok, purchase_id}` once the broker confirms the event. Otherwise
  it publishes nothing, except for `:broker_unavailable`, and returns the
  first error that applies, in this order:

    * `:product_unavailable` when the call to `product` fails.
    * `:product_bad_response` when `product` answers 200 but its answer is
      unusable, as `Cart.ProductClient.resolve_all/2` defines it. The entry
      for each SKU of the Cart must hold every field that the event's line
      and the stock check need, each of the type the contract gives it.
    * `{:unknown_sku, sku_ids}` when `product`'s `items` lack any of the
      Cart's SKUs, with each missing `sku_id`.
    * `:mixed_currency` when the SKUs carry more than one currency.
    * `{:insufficient_stock, sku_ids}` when a line's quantity is more than
      its SKU's `available_quantity`, with the `sku_id` of each such line.
    * `:broker_unavailable` when the broker does not confirm the event.

  So every refusal that concerns the Cart rests on a usable answer. Each
  list of `sku_id`s, and the event's lines, are in `sku_id` order.
  """
  @spec submit(String.t(), Cart.UserCart.lines()) :: {:ok, String.t()} | {:error, error()}
  def submit(user_id, lines) when is_binary(user_id) and is_map(lines) do
    sku_ids = lines |> Map.keys() |> Enum.sort()

    with {:ok, skus} <- resolve(sku_ids),
         :ok <- all_known(sku_ids, skus),
         {:ok, currency} <- one_currency(skus),
         :ok <- in_stock(sku_ids, lines, skus) do
      purchase_id = UUIDv7.generate()
      event = purchase_submitted(purchase_id, user_id, sku_ids, lines, skus, currency)
      publish(event, purchase_id)
    end
  end

  # The fields that the event's line and the stock check need, of each SKU
  # that product resolved, keyed by sku_id.
  defp resolve(sku_ids) do
    case Cart.ProductClient.resolve_all(sku_ids, &read_sku/1) do
      {:ok, skus} -> {:ok, skus}
      {:error, :bad_response} -> {:error, :product_bad_response}
      {:error, _reason} -> {:error, :product_unavailable}
    end
  end

  defp all_known(sku_ids, skus) do
    case Enum.reject(sku_ids, &Map.has_key?(skus, &1)) do
      [] -> :ok
      missing -> {:error, {:unknown_sku, missing}}
    end
  end

  # Each field must have the type the contract's SkuBatch schema gives it. A
  # description may be absent, but not null.
  defp read_sku(entry) do
    with {:ok, shop_id} <- field(entry, "shop_id", &is_binary/1),
         {:ok, sku_code} <- field(entry, "sku_code", &is_binary/1),
         {:ok, name} <- field(entry, "name", &is_binary/1),
         {:ok, price} <- field(entry, "price", &is_map/1),
         {:ok, amount} <- field(price, "amount", &is_binary/1, "price.amount"),
         {:ok, currency} <- field(price, "currency", &is_binary/1, "price.currency"),
         {:ok, available} <- field(entry, "available_quantity", &is_integer/1),
         {:ok, description} <- optional_field(entry, "description", &is_binary/1) do
      sku = %{
        shop_id: shop_id,
        sku_code: sku_code,
        name: name,
        unit_price: amount,
        currency: currency,
        available_quantity: available
      }

      {:ok, if(description, do: Map.put(sku, :description, description), else: sku)}
    end
  end

  defp field(map, key, valid?, name \\ nil) do
    case map do
      %{^key => value} -> if valid?.(value), do: {:ok, value}, else: {:error, name || key}
      _ -> {:error, name || key}
    end
  end

  defp optional_field(map, key, valid?) do
    if Map.has_key?(map, key), do: field(map, key, valid?), else: {:ok, nil}
  end

  defp one_currency(skus) do
    case skus |> Map.values() |> Enum.map(& &1.currency) |> Enum.uniq() do
      [currency] -> {:ok, currency}
      _currencies -> {:error, :mixed_currency}
    end
  end

  defp in_stock(sku_ids, lines, skus) do
    case Enum.filter(sku_ids, &(lines[&1].quantity > skus[&1].available_quantity)) do
      [] -> :ok
      short -> {:error, {:insufficient_stock, short}}
    end
  end

  defp purchase_submitted(purchase_id, user_id, sku_ids, lines, skus, currency) do
    %Cart.Event{
      id: UUIDv7.generate(),
      type: @type_name,
      occurred_at: DateTime.utc_now(),
      version: 1,
      data: %{
        purchase_id: purchase_id,
        user_id: user_id,
        delivery_address: @delivery_address,
        shipping: %{
          currency: currency,
          total: @zero,
          lines: Enum.map(sku_ids, &%{sku_id: &1, cost: @zero})
        },
        lines: Enum.map(sku_ids, &line(&1, lines[&1], skus[&1]))
      }
    }
  end

  # The event's line for sku_id: its sku_id and quantity from the Cart, and
  # every other field from product.
  defp line(sku_id, cart_line, sku) do
    sku
    |> Map.delete(:available_quantity)
    |> Map.merge(%{sku_id: sku_id, quantity: cart_line.quantity})
  end

  defp publish(event, purchase_id) do
    case Cart.Broker.publish(
           @exchange,
           event.type,
           Cart.Event.encode(event),
           Cart.Event.properties(event)
         ) do
      :ok -> {:ok, purchase_id}
      {:error, _reason} -> {:error, :broker_unavailable}
    end
  end
end
