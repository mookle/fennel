defmodule Order.Purchases do
  @moduledoc """
  Builds the `purchase.submitted` messages the tests consume, from the
  example in `contracts/events.md` (ADR-0015). A test changes a value of the
  example where it needs to, and never writes a payload by hand.

  Each message gets a new envelope `id` and a new `purchase_id`, so a test
  finds its rows and events by that `purchase_id`.
  """

  @doc """
  The example's `data`, with a new `purchase_id`, passed through `change`.
  """
  def data(change \\ & &1) do
    "purchase.submitted"
    |> Order.EventContract.example!()
    |> Map.fetch!("data")
    |> Map.put("purchase_id", UUIDv7.generate())
    |> change.()
  end

  @doc "The example message, with a new envelope `id` and `data` as its `data`."
  def envelope(data \\ data()) do
    "purchase.submitted"
    |> Order.EventContract.example!()
    |> Map.put("id", UUIDv7.generate())
    |> Map.put("data", data)
  end

  @doc "The JSON body of `envelope(data)`."
  def body(data \\ data()), do: JSON.encode!(envelope(data))

  @doc "Reads `data` as a Purchase, and fails when it is not valid."
  def purchase!(data \\ data()) do
    {:ok, purchase} = Order.Purchase.from_data(data)
    purchase
  end

  @doc """
  Adds to `data` a line of the shop `shop_id`, a copy of its first line with
  a new `sku_id`, and its shipping entry with the cost `cost`.
  """
  def add_line(data, shop_id, quantity, cost \\ "1.2500") do
    sku_id = UUIDv7.generate()

    line =
      data["lines"]
      |> hd()
      |> Map.merge(%{"sku_id" => sku_id, "shop_id" => shop_id, "quantity" => quantity})

    data
    |> Map.update!("lines", &(&1 ++ [line]))
    |> update_in(["shipping", "lines"], &(&1 ++ [%{"sku_id" => sku_id, "cost" => cost}]))
  end

  @doc """
  Applies each edit of `edits` to `data`, in order. An edit is
  `{:put, path, value}` or `{:delete, path}`, where `path` is a list of map
  keys and list indexes. A put at the index one past a list's end appends.
  """
  def edit(data, edits), do: Enum.reduce(edits, data, &edit_one(&2, &1))

  defp edit_one(data, {:put, path, value}), do: put(data, path, value)
  defp edit_one(data, {:delete, path}), do: delete(data, path)

  defp put(map, [key], value) when is_map(map), do: Map.put(map, key, value)
  defp put(list, [i], value) when is_list(list) and i == length(list), do: list ++ [value]
  defp put(list, [i], value) when is_list(list), do: List.replace_at(list, i, value)

  defp put(map, [key | rest], value) when is_map(map),
    do: Map.update!(map, key, &put(&1, rest, value))

  defp put(list, [i | rest], value) when is_list(list),
    do: List.update_at(list, i, &put(&1, rest, value))

  defp delete(map, [key]) when is_map(map), do: Map.delete(map, key)
  defp delete(list, [i]) when is_list(list), do: List.delete_at(list, i)
  defp delete(map, [key | rest]) when is_map(map), do: Map.update!(map, key, &delete(&1, rest))
  defp delete(list, [i | rest]) when is_list(list), do: List.update_at(list, i, &delete(&1, rest))
end
