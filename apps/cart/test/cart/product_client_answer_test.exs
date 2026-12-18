defmodule Cart.ProductClientAnswerTest do
  # The tests read the log, which capture_log takes from the whole node. The
  # async router tests log unusable answers too, so these run alone.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  # Every answer is the SkuBatch example from the product contract, with an
  # entry removed, duplicated or changed (ADR-0015).
  @sku_batch Cart.ProductContract.example!("SkuBatch")
  @first Enum.at(@sku_batch["items"], 0)
  @second Enum.at(@sku_batch["items"], 1)
  @sku_a @first["sku_id"]
  @sku_b @second["sku_id"]
  @missing_id hd(@sku_batch["missing"])

  defp serve(answer), do: Req.Test.stub(Cart.ProductClient, &Req.Test.json(&1, answer))

  defp with_items(items), do: %{@sku_batch | "items" => items}

  # Reads the entry's shop_id and name, or names the first that is missing or
  # not a string.
  defp read(entry) do
    case entry do
      %{"shop_id" => shop_id, "name" => name} when is_binary(shop_id) and is_binary(name) ->
        {:ok, {shop_id, name}}

      %{"shop_id" => shop_id} when is_binary(shop_id) ->
        {:error, "name"}

      _entry ->
        {:error, "shop_id"}
    end
  end

  # Runs `fun`, and returns its result and the lines that name an unusable
  # answer.
  defp unusable_lines(fun) do
    {result, log} = with_log([level: :warning], fun)
    lines = log |> String.split("\n") |> Enum.filter(&(&1 =~ "batchGet answer unusable"))
    {result, lines}
  end

  defp assert_unusable(fun, rule) do
    {result, lines} = unusable_lines(fun)

    assert result == {:error, :bad_response}
    assert [line] = lines
    assert line =~ "[warning]"
    assert line =~ "product batchGet answer unusable: #{rule}"
  end

  describe "resolve_all/2" do
    test "reads the entry of each id it is given, and leaves out an id that items lack" do
      serve(@sku_batch)

      {result, lines} =
        unusable_lines(fn ->
          Cart.ProductClient.resolve_all([@sku_a, @sku_b, @missing_id], &read/1)
        end)

      assert result ==
               {:ok,
                %{
                  @sku_a => {@first["shop_id"], @first["name"]},
                  @sku_b => {@second["shop_id"], @second["name"]}
                }}

      assert lines == []
    end

    test "does not read the entry for an id it was not given" do
      serve(with_items([@first, Map.delete(@second, "shop_id")]))

      assert Cart.ProductClient.resolve_all([@sku_a], &read/1) ==
               {:ok, %{@sku_a => {@first["shop_id"], @first["name"]}}}
    end

    for {name, answer, rule} <- [
          {"a body with no items list", Map.delete(@sku_batch, "items"),
           "the body has no items list"},
          {"items that are not a list", %{@sku_batch | "items" => @first},
           "the body has no items list"},
          {"a body that is not a JSON object", @sku_batch["items"], "the body has no items list"},
          {"an element of items with no sku_id",
           %{@sku_batch | "items" => [@first, Map.delete(@second, "sku_id")]},
           "an element of items has no sku_id string"},
          {"an element of items whose sku_id is null",
           %{@sku_batch | "items" => [@first, %{@second | "sku_id" => nil}]},
           "an element of items has no sku_id string"},
          {"an element of items that is not an object",
           %{@sku_batch | "items" => [@first, @second["sku_id"]]},
           "an element of items has no sku_id string"},
          {"an id it was given twice in items",
           %{@sku_batch | "items" => [@first, @second, @first]},
           "the sku_id #{@sku_a} appears more than once in items"},
          {"an id it was not given twice in items",
           %{@sku_batch | "items" => [@first, @second, @second]},
           "the sku_id #{@sku_b} appears more than once in items"},
          {"an entry the reader refuses",
           %{@sku_batch | "items" => [@first, Map.delete(@second, "name")]},
           "the entry for #{@sku_b} lacks name or holds it with the wrong type"}
        ] do
      test "returns {:error, :bad_response}, and logs the rule once, for #{name}" do
        serve(unquote(Macro.escape(answer)))

        assert_unusable(
          fn -> Cart.ProductClient.resolve_all([@sku_a, @sku_b], &read/1) end,
          unquote(rule)
        )
      end
    end

    test "checks the answer before it reads any entry" do
      serve(%{@sku_batch | "items" => [Map.delete(@first, "shop_id"), @second, @second]})

      assert_unusable(
        fn -> Cart.ProductClient.resolve_all([@sku_a], &read/1) end,
        "the sku_id #{@sku_b} appears more than once in items"
      )
    end

    test "returns the reason of a failed call, and logs no unusable answer" do
      Req.Test.stub(Cart.ProductClient, &Req.Test.transport_error(&1, :econnrefused))

      {result, lines} =
        unusable_lines(fn -> Cart.ProductClient.resolve_all([@sku_a], &read/1) end)

      assert {:error, %Req.TransportError{reason: :econnrefused}} = result
      assert lines == []
    end
  end

  describe "resolve/1" do
    test "gives the shop_id of the SKU's entry" do
      serve(@sku_batch)

      assert Cart.ProductClient.resolve(@sku_a) == {:ok, @first["shop_id"]}
    end

    test "returns {:error, :unknown_sku} when a usable answer lacks the SKU" do
      serve(@sku_batch)

      assert Cart.ProductClient.resolve(@missing_id) == {:error, :unknown_sku}
    end

    test "needs only the shop_id of the SKU's entry" do
      serve(with_items([Map.drop(@first, ["name", "price", "available_quantity"]), @second]))

      assert Cart.ProductClient.resolve(@sku_a) == {:ok, @first["shop_id"]}
    end

    for {name, entry} <- [
          {"no shop_id", Map.delete(@first, "shop_id")},
          {"a shop_id that is a number", %{@first | "shop_id" => 42}}
        ] do
      test "returns {:error, :bad_response}, and logs the rule once, for an entry with #{name}" do
        serve(with_items([unquote(Macro.escape(entry)), @second]))

        assert_unusable(
          fn -> Cart.ProductClient.resolve(@sku_a) end,
          "the entry for #{@sku_a} lacks shop_id or holds it with the wrong type"
        )
      end
    end

    test "returns {:error, :bad_response} rather than unknown_sku for an unusable answer" do
      serve(with_items([Map.delete(@second, "sku_id")]))

      assert_unusable(
        fn -> Cart.ProductClient.resolve(@missing_id) end,
        "an element of items has no sku_id string"
      )
    end
  end
end
