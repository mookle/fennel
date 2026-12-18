defmodule Order.PurchaseTest do
  use ExUnit.Case, async: true

  @moduletag :capture_log

  import Order.Purchases, only: [data: 0, edit: 2]

  # The sku_id of each line of the example in contracts/events.md.
  @sku_a "019df244-fa20-72b6-a1cf-300ff7354d1d"
  @sku_b "019dfdbc-4f70-7952-bc65-165ee40433e7"

  @not_amount "is not a decimal string with four places that fits NUMERIC(15,4)"

  defp reason(edits) do
    assert {:error, reason} = Order.Purchase.from_data(edit(data(), edits))
    reason
  end

  test "the example in contracts/events.md is valid" do
    data = data()
    assert {:ok, purchase} = Order.Purchase.from_data(data)

    assert purchase.purchase_id == data["purchase_id"]
    assert purchase.user_id == "user_1"

    assert Enum.map(purchase.lines, &{&1.sku_id, &1.shop_id, &1.quantity}) == [
             {@sku_a, "shop_42", 1},
             {@sku_b, "shop_7", 2}
           ]

    assert purchase.shipping.currency == "GBP"

    assert Enum.map(purchase.shipping.lines, &{&1.sku_id, &1.cost}) == [
             {@sku_a, "3.9500"},
             {@sku_b, "0.0000"}
           ]
  end

  test "unknown keys are ignored" do
    data =
      edit(data(), [
        {:put, ["payment_method_ref"], "card_1"},
        {:put, ["lines", 0, "colour"], "red"}
      ])

    assert {:ok, _purchase} = Order.Purchase.from_data(data)
  end

  test "user_id and shop_id may be any string, the empty one included" do
    data = edit(data(), [{:put, ["user_id"], ""}, {:put, ["lines", 0, "shop_id"], ""}])

    assert {:ok, purchase} = Order.Purchase.from_data(data)
    assert purchase.user_id == ""
    assert hd(purchase.lines).shop_id == ""
  end

  test "an optional field may be absent" do
    data =
      edit(data(), [
        {:delete, ["delivery_address", "name"]},
        {:delete, ["delivery_address", "postcode"]},
        {:delete, ["lines", 0, "description"]}
      ])

    assert {:ok, purchase} = Order.Purchase.from_data(data)
    assert Enum.all?(purchase.lines, &(&1.description == nil))
  end

  test "the delivery address holds the keys the Purchase carried, and no other" do
    data = edit(data(), [{:put, ["delivery_address", "region_id"], "LND"}])

    assert {:ok, purchase} = Order.Purchase.from_data(data)

    assert Order.Purchase.delivery_address(purchase) == %{
             name: "Ada Lovelace",
             line1: "12 Fennel Street",
             city: "London",
             postcode: "N1 9GU",
             country_id: "GB",
             region_id: "LND"
           }

    {:ok, purchase} =
      Order.Purchase.from_data(edit(data(), [{:delete, ["delivery_address", "name"]}]))

    refute Map.has_key?(Order.Purchase.delivery_address(purchase), :name)
  end

  describe "line 14: the reason names the first check that fails" do
    for {name, edits, want} <- [
          # Every required field is present, not null, and of its type.
          {"no purchase_id", [{:delete, ["purchase_id"]}], "data.purchase_id is missing"},
          {"a null user_id", [{:put, ["user_id"], nil}], "data.user_id is null"},
          {"a user_id that is a number", [{:put, ["user_id"], 7}],
           "data.user_id is not a string"},
          {"no delivery_address", [{:delete, ["delivery_address"]}],
           "data.delivery_address is missing"},
          {"a delivery_address that is a string", [{:put, ["delivery_address"], "here"}],
           "data.delivery_address is not an object"},
          {"an address with no line1", [{:delete, ["delivery_address", "line1"]}],
           "data.delivery_address.line1 is missing"},
          {"an address with a null name", [{:put, ["delivery_address", "name"], nil}],
           "data.delivery_address.name is null"},
          {"no shipping", [{:delete, ["shipping"]}], "data.shipping is missing"},
          {"no shipping.lines", [{:delete, ["shipping", "lines"]}],
           "data.shipping.lines is missing"},
          {"a shipping line with no cost", [{:delete, ["shipping", "lines", 0, "cost"]}],
           "data.shipping.lines[0].cost is missing"},
          {"no lines", [{:delete, ["lines"]}], "data.lines is missing"},
          {"lines that are not a list", [{:put, ["lines"], "two"}],
           "data.lines is not a list of objects"},
          {"a line that is not an object", [{:put, ["lines", 0], 1}],
           "data.lines is not a list of objects"},
          {"a line with no shop_id", [{:delete, ["lines", 0, "shop_id"]}],
           "data.lines[0].shop_id is missing"},
          {"a second line with no sku_code", [{:delete, ["lines", 1, "sku_code"]}],
           "data.lines[1].sku_code is missing"},
          {"a null description", [{:put, ["lines", 0, "description"], nil}],
           "data.lines[0].description is null"},
          {"a quantity that is a string", [{:put, ["lines", 0, "quantity"], "1"}],
           "data.lines[0].quantity is not an integer"},
          {"a quantity that is a fraction", [{:put, ["lines", 0, "quantity"], 1.5}],
           "data.lines[0].quantity is not an integer"},
          # lines has at least one entry, and each quantity is at least 1.
          {"no line", [{:put, ["lines"], []}], "data.lines is empty"},
          {"a quantity of 0", [{:put, ["lines", 0, "quantity"], 0}],
           "data.lines[0].quantity is less than 1"},
          # Each id is a lowercase UUID.
          {"a purchase_id in capitals", [{:put, ["purchase_id"], String.upcase(@sku_a)}],
           "data.purchase_id is not a lowercase UUID"},
          {"a line's sku_id that is not a UUID", [{:put, ["lines", 0, "sku_id"], "sku-1"}],
           "data.lines[0].sku_id is not a lowercase UUID"},
          {"a shipping sku_id that is not a UUID",
           [{:put, ["shipping", "lines", 0, "sku_id"], "sku-1"}],
           "data.shipping.lines[0].sku_id is not a lowercase UUID"},
          # Each amount has exactly four places and fits NUMERIC(15,4).
          {"a unit_price with two places", [{:put, ["lines", 0, "unit_price"], "24.00"}],
           "data.lines[0].unit_price #{@not_amount}"},
          {"a unit_price with twelve integer digits",
           [{:put, ["lines", 0, "unit_price"], "100000000000.0000"}],
           "data.lines[0].unit_price #{@not_amount}"},
          {"a negative unit_price", [{:put, ["lines", 0, "unit_price"], "-1.0000"}],
           "data.lines[0].unit_price #{@not_amount}"},
          {"a unit_price followed by a newline", [{:put, ["lines", 0, "unit_price"], "1.0000\n"}],
           "data.lines[0].unit_price #{@not_amount}"},
          {"a unit_price that is a number", [{:put, ["lines", 0, "unit_price"], 24}],
           "data.lines[0].unit_price is not a string"},
          {"a shipping total with no places", [{:put, ["shipping", "total"], "3"}],
           "data.shipping.total #{@not_amount}"},
          {"a shipping cost with five places",
           [{:put, ["shipping", "lines", 0, "cost"], "3.95000"}],
           "data.shipping.lines[0].cost #{@not_amount}"},
          # Each currency is three capital letters, and each line's is shipping's.
          {"a line currency in lower case", [{:put, ["lines", 0, "currency"], "gbp"}],
           "data.lines[0].currency is not three capital letters"},
          {"a shipping currency of four letters", [{:put, ["shipping", "currency"], "GBPX"}],
           "data.shipping.currency is not three capital letters"},
          {"a line currency other than shipping's", [{:put, ["lines", 0, "currency"], "EUR"}],
           "data.lines hold the currency EUR for the sku_id #{@sku_a}, " <>
             "which is not shipping.currency GBP"},
          # No sku_id twice in lines, and shipping.lines matches lines.
          {"an sku_id twice in lines", [{:put, ["lines", 1, "sku_id"], @sku_a}],
           "data.lines hold the sku_id #{@sku_a} more than once"},
          {"an sku_id twice in shipping.lines",
           [{:put, ["shipping", "lines", 1, "sku_id"], @sku_a}],
           "data.shipping lines hold the sku_id #{@sku_a} more than once"},
          {"no shipping entry for a line", [{:delete, ["shipping", "lines", 1]}],
           "data.shipping lines hold no entry for the sku_id #{@sku_b} of lines"},
          {"a shipping entry for no line",
           [
             {:put, ["shipping", "lines", 2],
              %{"sku_id" => "019e0000-0000-7000-8000-000000000001", "cost" => "1.0000"}}
           ],
           "data.shipping lines hold the sku_id 019e0000-0000-7000-8000-000000000001, " <>
             "which lines do not"}
        ] do
      test "#{name}" do
        assert reason(unquote(Macro.escape(edits))) == unquote(want)
      end
    end

    test "a list given as an object keyed by index, as Ecto takes form params, is not a list" do
      data = data()
      by_index = fn list -> list |> Enum.with_index(&{"#{&2}", &1}) |> Map.new() end

      assert reason([{:put, ["lines"], by_index.(data["lines"])}]) ==
               "data.lines is not a list of objects"

      assert reason([{:put, ["shipping", "lines"], by_index.(data["shipping"]["lines"])}]) ==
               "data.shipping.lines is not a list of objects"
    end

    test "an object's own checks run before the checks of the objects it holds" do
      assert reason([{:delete, ["lines", 0, "shop_id"]}, {:delete, ["user_id"]}]) ==
               "data.user_id is missing"
    end

    test "the checks across fields run once every field passes its own" do
      assert reason([
               {:put, ["lines", 0, "currency"], "EUR"},
               {:put, ["lines", 1, "quantity"], 0}
             ]) == "data.lines[1].quantity is less than 1"
    end
  end
end
