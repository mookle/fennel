defmodule Order.OrdersTest do
  use ExUnit.Case, async: true

  @moduletag :capture_log

  import Ecto.Query
  import Order.Purchases

  alias Order.Repo
  alias Order.Schema
  alias Order.Schema.{OrderSku, OrderStatusHistory, ProcessedEvent}

  @uuidv7 ~r/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
  end

  defp orders(purchase_id) do
    Repo.all(from(o in Schema.Order, where: o.purchase_id == ^purchase_id, order_by: o.shop_id))
  end

  defp skus(order_id) do
    Repo.all(from(s in OrderSku, where: s.order_id == ^order_id, order_by: s.sku_id))
  end

  defp statuses(order_id) do
    Repo.all(from(h in OrderStatusHistory, where: h.order_id == ^order_id))
  end

  defp processed(purchase_id) do
    Repo.all(from(p in ProcessedEvent, where: p.purchase_id == ^purchase_id))
  end

  # Every row stored for the Purchase, to compare before and after.
  defp snapshot(purchase_id) do
    orders = orders(purchase_id)

    %{
      orders: orders,
      skus: Enum.flat_map(orders, &skus(&1.id)),
      statuses: Enum.flat_map(orders, &statuses(&1.id)),
      processed: processed(purchase_id)
    }
  end

  defp create!(data) do
    purchase = purchase!(data)
    assert {:ok, :created} = Order.Orders.create(purchase)
    purchase
  end

  describe "line 1: a new Purchase" do
    test "creates exactly one Order for each distinct shop_id of its lines" do
      data = data() |> add_line("shop_9", 3) |> add_line("shop_42", 4)
      create!(data)

      assert data["purchase_id"] |> orders() |> Enum.map(& &1.shop_id) ==
               ["shop_42", "shop_7", "shop_9"]
    end

    test "each Order stores the Purchase's purchase_id, user_id and delivery_address" do
      data = data(&Map.put(&1, "user_id", "user_77"))
      create!(data)

      for order <- orders(data["purchase_id"]) do
        assert order.purchase_id == data["purchase_id"]
        assert order.user_id == "user_77"
        assert order.delivery_address == data["delivery_address"]
      end
    end

    test "the delivery_address holds only the keys the Purchase carried" do
      data = edit(data(), [{:delete, ["delivery_address", "postcode"]}])
      create!(data)

      for order <- orders(data["purchase_id"]) do
        assert order.delivery_address == Map.delete(data()["delivery_address"], "postcode")
        refute Map.has_key?(order.delivery_address, "postcode")
      end
    end

    test "each Order has an id of its own, a lowercase UUIDv7" do
      data = data() |> add_line("shop_9", 3)
      create!(data)

      ids = data["purchase_id"] |> orders() |> Enum.map(& &1.id)
      assert length(Enum.uniq(ids)) == 3
      for id <- ids, do: assert(id =~ @uuidv7)
    end
  end

  describe "line 2: each Order's OrderSkus" do
    test "are one for each line of its shop, and none for another shop's lines" do
      data = data() |> add_line("shop_42", 4)
      create!(data)

      by_shop =
        Map.new(orders(data["purchase_id"]), fn o ->
          {o.shop_id, Enum.map(skus(o.id), & &1.sku_id)}
        end)

      want = fn shop ->
        data["lines"]
        |> Enum.filter(&(&1["shop_id"] == shop))
        |> Enum.map(& &1["sku_id"])
        |> Enum.sort()
      end

      assert by_shop == %{"shop_42" => want.("shop_42"), "shop_7" => want.("shop_7")}
      assert length(by_shop["shop_42"]) == 2
    end

    test "take each field from the line, and the shipping cost of the line's sku_id" do
      data = data()
      create!(data)

      costs = Map.new(data["shipping"]["lines"], &{&1["sku_id"], &1["cost"]})
      lines = Map.new(data["lines"], &{&1["sku_id"], &1})

      stored = data["purchase_id"] |> orders() |> Enum.flat_map(&skus(&1.id))
      assert length(stored) == 2

      for sku <- stored do
        line = lines[sku.sku_id]
        assert sku.sku_code == line["sku_code"]
        assert sku.name == line["name"]
        assert sku.description == line["description"]
        assert Decimal.equal?(sku.unit_price, Decimal.new(line["unit_price"]))
        assert sku.currency == line["currency"]
        assert sku.quantity == line["quantity"]
        assert Decimal.equal?(sku.line_shipping_cost, Decimal.new(costs[sku.sku_id]))
      end
    end

    test "store a null description for a line that has none" do
      data = data()
      create!(data)

      # The example's second line, of shop_7, has no description.
      refute Map.has_key?(Enum.at(data["lines"], 1), "description")
      [order_42, order_7] = orders(data["purchase_id"])

      assert [%{description: "Hand-made silver pendant on a fine chain."}] = skus(order_42.id)
      assert [%{description: nil}] = skus(order_7.id)
    end

    test "store each amount as exactly the decimal its string carries" do
      data =
        edit(data(), [
          {:put, ["lines", 0, "unit_price"], "99999999999.9999"},
          {:put, ["shipping", "lines", 0, "cost"], "0.0001"}
        ])

      create!(data)
      [order_42, _order_7] = orders(data["purchase_id"])
      [sku] = skus(order_42.id)

      assert Decimal.to_string(sku.unit_price, :normal) == "99999999999.9999"
      assert Decimal.to_string(sku.line_shipping_cost, :normal) == "0.0001"
    end
  end

  test "line 3: each new Order stores exactly one placed row, with a null reason" do
    data = data()
    create!(data)

    for order <- orders(data["purchase_id"]) do
      assert [%{status: :placed, reason: nil, id: id}] = statuses(order.id)
      assert id =~ @uuidv7
    end
  end

  test "line 4: a new Purchase stores its purchase_id in processed_events exactly once" do
    data = data()
    create!(data)

    assert [%{purchase_id: purchase_id}] = processed(data["purchase_id"])
    assert purchase_id == data["purchase_id"]
  end

  describe "line 5: a failed write" do
    # Postgres refuses a NUL character in text, so the insert of the second
    # shop's OrderSku fails after the processed_events row, the first shop's
    # Order, its OrderSku and its placed row.
    @nul_description [{:put, ["lines", 1, "description"], "a wrap\u0000set"}]

    test "stores none of the Purchase's rows, and raises" do
      data = edit(data(), @nul_description)

      assert_raise Postgrex.Error, fn -> Order.Orders.create(purchase!(data)) end

      assert snapshot(data["purchase_id"]) == %{orders: [], skus: [], statuses: [], processed: []}
    end

    test "leaves the Purchase new, so the next delivery creates its Orders" do
      data = edit(data(), @nul_description)
      assert_raise Postgrex.Error, fn -> Order.Orders.create(purchase!(data)) end

      assert {:ok, :created} =
               Order.Orders.create(
                 purchase!(edit(data, [{:delete, ["lines", 1, "description"]}]))
               )

      assert length(orders(data["purchase_id"])) == 2
    end
  end

  describe "line 11: a redelivery" do
    test "stores nothing new" do
      data = data()
      create!(data)
      before = snapshot(data["purchase_id"])

      assert {:ok, :redelivery} = Order.Orders.create(purchase!(data))
      assert snapshot(data["purchase_id"]) == before
    end

    test "stores nothing new when its lines, user_id, delivery_address and shipping differ" do
      data = data()
      create!(data)
      before = snapshot(data["purchase_id"])

      changed =
        data
        |> add_line("shop_9", 5)
        |> edit([
          {:put, ["user_id"], "user_2"},
          {:put, ["delivery_address", "city"], "Leeds"},
          {:put, ["lines", 0, "quantity"], 7},
          {:put, ["shipping", "lines", 0, "cost"], "9.9900"}
        ])

      assert {:ok, :redelivery} = Order.Orders.create(purchase!(changed))
      assert snapshot(data["purchase_id"]) == before
    end
  end

  test "of_purchase/1 gives each Order with its OrderSkus and its latest status" do
    data = data()
    create!(data)

    assert [{%{shop_id: "shop_42", skus: [_]}, %{status: :placed}}, {%{shop_id: "shop_7"}, _}] =
             Order.Orders.of_purchase(data["purchase_id"])
  end
end
