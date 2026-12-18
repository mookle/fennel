defmodule Cart.CheckoutTest do
  # Checkout publishes through the one named Cart.Broker, which each test
  # starts on the fake, so the tests run alone.
  use ExUnit.Case, async: false

  # A failed publish or a failed call to product logs a warning, which
  # Cart.BrokerTest and Cart.ProductClientTest read.
  @moduletag :capture_log

  import ExUnit.CaptureLog
  import Plug.Test
  import Plug.Conn

  alias Cart.FakeBroker

  @opts Cart.Router.init([])
  @password "test-amqp-password-7c1e"
  @url "amqp://cart:#{@password}@rabbitmq.test:5672"
  @uuidv7 ~r/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/

  # Every reply of the stubbed product comes from the SkuBatch example in the
  # product contract, with a value changed where a test needs it (ADR-0015).
  @sku_batch Cart.ProductContract.example!("SkuBatch")
  @item_a Enum.at(@sku_batch["items"], 0)
  @item_b Enum.at(@sku_batch["items"], 1)
  @sku_a @item_a["sku_id"]
  @sku_b @item_b["sku_id"]
  @missing_id hd(@sku_batch["missing"])
  @token Application.compile_env!(:cart, :product_token)

  # The stock the stubbed product reports for each SKU, unless a test says
  # otherwise. The example's own is 3 of the first SKU and none of the second.
  @stock 10

  # The delivery address that every checkout publishes, a placeholder until
  # the buyer can set one (roadmap item 39).
  @placeholder_address %{
    "name" => "Ada Lovelace",
    "line1" => "12 Fennel Street",
    "city" => "London",
    "postcode" => "N1 9GU",
    "country_id" => "GB"
  }

  setup do
    control = FakeBroker.start()

    start_supervised!(
      {Cart.Broker, url: @url, client: {FakeBroker, control}, reconnect_interval: 20}
    )

    wait_connected()
    serve(batch())
    {:ok, control: control}
  end

  defp wait_connected(tries \\ 100) do
    cond do
      Cart.Broker.connected?() -> :ok
      tries == 0 -> flunk("Cart.Broker did not connect to the fake")
      true -> Process.sleep(10) && wait_connected(tries - 1)
    end
  end

  # The product stub.

  # The SkuBatch example, with @stock of each SKU, and each item merged with
  # the fields that `changes` gives for its sku_id. A field whose value is
  # :absent is removed.
  defp batch(changes \\ %{}) do
    items =
      for item <- @sku_batch["items"] do
        item
        |> Map.put("available_quantity", @stock)
        |> merge(Map.get(changes, item["sku_id"], %{}))
      end

    %{@sku_batch | "items" => items}
  end

  defp merge(item, fields) do
    Enum.reduce(fields, item, fn
      {key, :absent}, acc -> Map.delete(acc, key)
      {key, value}, acc -> Map.put(acc, key, value)
    end)
  end

  defp price(item, fields), do: Map.merge(item["price"], fields)

  defp serve(batch), do: Req.Test.stub(Cart.ProductClient, &Req.Test.json(&1, batch))

  # Serves any id it is sent, with the fields of the first SkuBatch item under
  # that id, @stock of each.
  defp serve_any do
    template = Map.put(@item_a, "available_quantity", @stock)

    Req.Test.stub(Cart.ProductClient, fn conn ->
      items = for id <- requested_ids(conn), do: Map.put(template, "sku_id", id)
      Req.Test.json(conn, %{"items" => items, "missing" => []})
    end)
  end

  # Serves `batch`, and reports each request to the test process as
  # {:product_request, conn} first.
  defp serve_reporting(batch) do
    test = self()

    Req.Test.stub(Cart.ProductClient, fn conn ->
      send(test, {:product_request, conn})
      Req.Test.json(conn, batch)
    end)
  end

  # Serves `batch`, but holds each request for exactly the ids `held` until
  # the test sends :go to the process it reports in {:held, pid}.
  defp serve_held(batch, held) do
    test = self()

    Req.Test.stub(Cart.ProductClient, fn conn ->
      if requested_ids(conn) == held do
        send(test, {:held, self()})

        receive do
          :go -> :ok
        end
      end

      Req.Test.json(conn, batch)
    end)
  end

  defp requested_ids(conn), do: for({"sku_ids", id} <- query_pairs(conn), do: id)

  defp query_pairs(conn), do: Enum.to_list(URI.query_decoder(conn.query_string))

  # The API.

  defp post(path, body \\ nil) do
    conn =
      case body do
        nil -> conn(:post, path)
        body -> conn(:post, path, JSON.encode!(body))
      end

    Cart.Router.call(conn, @opts)
  end

  # A user id no other test uses.
  defp new_user, do: "user-#{System.unique_integer([:positive])}"

  defp add(user, sku_id, quantity) do
    post("/v1/users/#{user}/cart/items", %{sku_id: sku_id, quantity: quantity})
  end

  defp checkout(user), do: post("/v1/users/#{user}/cart/checkout")

  # Lets the process of the Cart of `user`, a path segment, call the product stub, which the
  # test process owns. The process starts under the DynamicSupervisor, so it
  # is not one of the test's callers.
  defp allow_cart(user) do
    :ok = Req.Test.allow(Cart.ProductClient, self(), Cart.UserCart.whereis(URI.decode(user)))
  end

  # A new user whose Cart holds `quantities`, a list of {sku_id, quantity},
  # added with the stub in place.
  defp cart(quantities, user \\ new_user()) do
    for {sku_id, quantity} <- quantities, do: assert(add(user, sku_id, quantity).status == 201)
    allow_cart(user)
    user
  end

  # The Cart's lines as the process holds them, each with the shop_id the
  # SkuBatch example gives its SKU.
  defp held(quantities) do
    shops = Map.new(@sku_batch["items"], &{&1["sku_id"], &1["shop_id"]})

    Map.new(quantities, fn {sku_id, quantity} ->
      {sku_id, %{shop_id: Map.get(shops, sku_id, @item_a["shop_id"]), quantity: quantity}}
    end)
  end

  defp body(conn), do: JSON.decode!(conn.resp_body)

  # The one message the fake received, as {envelope, message}.
  defp published! do
    assert_received {:fake_publish, exchange, routing_key, payload, properties}
    refute_received {:fake_publish, _, _, _, _}

    {JSON.decode!(payload),
     %{exchange: exchange, routing_key: routing_key, properties: properties}}
  end

  defp data!, do: elem(published!(), 0)["data"]

  # Checks out a Cart holding `quantities`, asserts the 202, and returns the
  # event's data.
  defp submitted!(quantities) do
    assert checkout(cart(quantities)).status == 202
    data!()
  end

  defp lines_by_sku(data), do: Map.new(data["lines"], &{&1["sku_id"], &1})

  defp assert_error(conn, status, code) do
    assert conn.status == status
    assert get_resp_header(conn, "content-type") == ["application/json"]
    assert %{"code" => ^code, "message" => message} = body = body(conn)
    assert is_binary(message)
    body
  end

  # A failed checkout: its reply, no message published, and the Cart
  # unchanged.
  defp assert_refused(user, status, code) do
    before = Cart.UserCart.lines(user)
    assert is_map(before)

    body = assert_error(checkout(user), status, code)
    refute_received {:fake_publish, _, _, _, _}
    assert Cart.UserCart.lines(user) == before
    body
  end

  defp assert_broker_unavailable(conn) do
    assert_error(conn, 502, "broker_unavailable")
    refute conn.resp_body =~ @password
  end

  defp schema,
    do: JSV.build!(Cart.EventContract.data_schema!("purchase.submitted"), formats: true)

  describe "a checkout that the broker confirms" do
    test "replies 202 with a lowercase UUIDv7 purchase_id, the event's data.purchase_id" do
      conn = checkout(cart([{@sku_a, 2}]))

      assert conn.status == 202
      assert get_resp_header(conn, "content-type") == ["application/json"]
      assert %{"purchase_id" => purchase_id} = body(conn)
      assert map_size(body(conn)) == 1
      assert purchase_id =~ @uuidv7
      assert data!()["purchase_id"] == purchase_id
    end

    test "publishes one message, then waits 5 seconds at most for its confirm, before it answers" do
      assert checkout(cart([{@sku_a, 2}])).status == 202

      assert_received {:fake_publish, _, _, _, _}
      assert_received {:fake_wait, 5_000}
      refute_received {:fake_publish, _, _, _, _}
    end

    test "publishes to fennel.events with routing key purchase.submitted, as persistent JSON" do
      assert checkout(cart([{@sku_a, 2}])).status == 202
      {envelope, message} = published!()

      assert message.exchange == "fennel.events"
      assert message.routing_key == "purchase.submitted"

      assert Enum.sort(message.properties) ==
               Enum.sort(
                 persistent: true,
                 content_type: "application/json",
                 type: "purchase.submitted",
                 message_id: envelope["id"]
               )
    end

    test "generates a purchase_id and an envelope id of its own for each checkout" do
      replies =
        for _ <- 1..3 do
          conn = checkout(cart([{@sku_a, 2}]))
          {envelope, _message} = published!()
          {body(conn)["purchase_id"], envelope["id"], envelope["data"]["purchase_id"]}
        end

      purchase_ids = Enum.map(replies, &elem(&1, 0))
      event_ids = Enum.map(replies, &elem(&1, 1))

      assert Enum.map(replies, &elem(&1, 2)) == purchase_ids
      assert Enum.uniq(purchase_ids) == purchase_ids
      assert Enum.uniq(event_ids) == event_ids
      assert MapSet.disjoint?(MapSet.new(purchase_ids), MapSet.new(event_ids))
      for id <- purchase_ids ++ event_ids, do: assert(id =~ @uuidv7)
    end

    test "publishes an envelope with exactly id, type, occurred_at of the checkout, version and data" do
      user = cart([{@sku_a, 2}])
      started = DateTime.utc_now()
      assert checkout(user).status == 202
      finished = DateTime.utc_now()
      {envelope, _message} = published!()

      assert envelope |> Map.keys() |> Enum.sort() == [
               "data",
               "id",
               "occurred_at",
               "type",
               "version"
             ]

      assert envelope["type"] == "purchase.submitted"
      assert envelope["version"] === 1

      # RFC 3339 in UTC, with a Z offset.
      assert envelope["occurred_at"] =~
               ~r/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$/

      assert {:ok, occurred_at, 0} = DateTime.from_iso8601(envelope["occurred_at"])
      assert DateTime.compare(occurred_at, started) != :lt
      assert DateTime.compare(occurred_at, finished) != :gt
    end

    test "publishes data that validates against the purchase.submitted data schema" do
      data = submitted!([{@sku_a, 2}, {@sku_b, 3}])

      assert {:ok, _} = JSV.validate(data, schema())
    end

    test "the schema check rejects data that breaks the contract" do
      # So a pass above means the validator checks the schema, not nothing.
      data = submitted!([{@sku_a, 2}, {@sku_b, 3}])

      bad =
        Map.update!(data, "lines", fn [line | rest] -> [Map.put(line, "quantity", 0) | rest] end)

      assert {:error, _} = JSV.validate(bad, schema())
      assert {:error, _} = JSV.validate(Map.put(data, "purchase_id", "not-a-uuid"), schema())
    end

    test "resolves every line of the cart with one call to product, with the bearer token" do
      user = cart([{@sku_b, 1}, {@sku_a, 2}])
      serve_reporting(batch())

      assert checkout(user).status == 202

      assert_received {:product_request, request}
      assert request.method == "GET"
      assert request.request_path == "/v1/skus:batchGet"
      assert Enum.sort(requested_ids(request)) == Enum.sort([@sku_a, @sku_b])
      assert get_req_header(request, "authorization") == ["Bearer #{@token}"]
      refute_received {:product_request, _}
    end

    test "resolves a cart of 100 SKUs with one call, and submits all 100 lines" do
      serve_any()
      ids = for n <- 1..100, do: sku_id(n)
      user = cart(for id <- ids, do: {id, 1})
      test = self()

      Req.Test.stub(Cart.ProductClient, fn conn ->
        send(test, {:product_request, requested_ids(conn)})
        template = Map.put(@item_a, "available_quantity", @stock)
        items = for id <- requested_ids(conn), do: Map.put(template, "sku_id", id)
        Req.Test.json(conn, %{"items" => items, "missing" => []})
      end)

      assert checkout(user).status == 202

      assert_received {:product_request, requested}
      assert Enum.sort(requested) == ids
      refute_received {:product_request, _}
      assert data!()["lines"] |> Enum.map(& &1["sku_id"]) |> Enum.sort() == ids
    end
  end

  describe "the event's lines" do
    test "hold one line for each line of the cart, with its sku_id and quantity" do
      data = submitted!([{@sku_a, 2}, {@sku_b, 3}, {@sku_a, 4}])

      assert length(data["lines"]) == 2
      lines = lines_by_sku(data)
      assert lines[@sku_a]["quantity"] == 6
      assert lines[@sku_b]["quantity"] == 3
    end

    test "take every other field from product's answer at checkout, not from the add" do
      user = cart([{@sku_a, 2}, {@sku_b, 3}])

      serve(
        batch(%{
          @sku_a => %{
            "shop_id" => "shop_x",
            "sku_code" => "CODE-X",
            "name" => "A renamed necklace",
            "description" => "A new description.",
            "price" => price(@item_a, %{"amount" => "30.5000"})
          },
          @sku_b => %{"shop_id" => "shop_y"}
        })
      )

      assert checkout(user).status == 202
      lines = lines_by_sku(data!())

      assert lines[@sku_a] == %{
               "sku_id" => @sku_a,
               "shop_id" => "shop_x",
               "sku_code" => "CODE-X",
               "name" => "A renamed necklace",
               "description" => "A new description.",
               "unit_price" => "30.5000",
               "currency" => @item_a["price"]["currency"],
               "quantity" => 2
             }

      assert lines[@sku_b]["shop_id"] == "shop_y"
    end

    test "copy the SkuBatch example's fields, and carry a description only when product gives one" do
      lines = lines_by_sku(submitted!([{@sku_a, 2}, {@sku_b, 3}]))

      for {item, quantity} <- [{@item_a, 2}, {@item_b, 3}] do
        want =
          %{
            "sku_id" => item["sku_id"],
            "shop_id" => item["shop_id"],
            "sku_code" => item["sku_code"],
            "name" => item["name"],
            "unit_price" => item["price"]["amount"],
            "currency" => item["price"]["currency"],
            "quantity" => quantity
          }
          |> then(fn line ->
            if Map.has_key?(item, "description"),
              do: Map.put(line, "description", item["description"]),
              else: line
          end)

        assert lines[item["sku_id"]] == want
      end

      # The control: the example gives one SKU a description, and not the
      # other.
      assert is_binary(@item_a["description"])
      refute Map.has_key?(@item_b, "description")
      refute Map.has_key?(lines[@sku_b], "description")
    end

    test "are in sku_id order" do
      data = submitted!([{@sku_b, 1}, {@sku_a, 1}])

      assert Enum.map(data["lines"], & &1["sku_id"]) == Enum.sort([@sku_a, @sku_b])
    end
  end

  describe "the event's user and address" do
    test "user_id is the path's user_id, as the router decodes it" do
      n = System.unique_integer([:positive])
      user = cart([{@sku_a, 1}], "user%20#{n}")

      assert checkout(user).status == 202
      assert data!()["user_id"] == "user #{n}"
    end

    test "delivery_address is the fixed placeholder" do
      assert submitted!([{@sku_a, 1}])["delivery_address"] == @placeholder_address
    end
  end

  describe "the event's shipping" do
    test "is zero, in the lines' one currency, with one line for each sku_id of the cart" do
      user = cart([{@sku_a, 2}, {@sku_b, 3}])

      serve(
        batch(%{
          @sku_a => %{"price" => price(@item_a, %{"currency" => "EUR"})},
          @sku_b => %{"price" => price(@item_b, %{"currency" => "EUR"})}
        })
      )

      assert checkout(user).status == 202
      data = data!()

      assert data["shipping"] == %{
               "currency" => "EUR",
               "total" => "0.0000",
               "lines" => [
                 %{"sku_id" => Enum.min([@sku_a, @sku_b]), "cost" => "0.0000"},
                 %{"sku_id" => Enum.max([@sku_a, @sku_b]), "cost" => "0.0000"}
               ]
             }

      assert Enum.map(data["lines"], & &1["currency"]) == ["EUR", "EUR"]
    end

    test "every amount in data is a string with exactly four decimal places" do
      data = submitted!([{@sku_a, 2}, {@sku_b, 3}])

      amounts =
        [data["shipping"]["total"]] ++
          Enum.map(data["shipping"]["lines"], & &1["cost"]) ++
          Enum.map(data["lines"], & &1["unit_price"])

      assert length(amounts) == 5
      for amount <- amounts, do: assert(amount =~ ~r/^-?\d+\.\d{4}$/)
    end
  end

  describe "after a checkout replies 202" do
    test "the user has no cart, and a second checkout replies 404 cart_not_found and publishes nothing" do
      user = cart([{@sku_a, 2}])
      pid = Cart.UserCart.whereis(user)
      ref = Process.monitor(pid)

      assert checkout(user).status == 202
      published!()

      assert Cart.UserCart.whereis(user) == nil
      assert_receive {:DOWN, ^ref, :process, ^pid, :normal}

      assert_error(checkout(user), 404, "cart_not_found")
      refute_received {:fake_publish, _, _, _, _}
    end

    test "the user's next add creates a new cart, holding only the new line" do
      user = cart([{@sku_a, 2}, {@sku_b, 1}])
      old = Cart.UserCart.whereis(user)
      assert checkout(user).status == 202
      published!()

      conn = add(user, @sku_b, 4)

      assert conn.status == 201
      assert body(conn) == %{"sku_id" => @sku_b, "shop_id" => @item_b["shop_id"], "quantity" => 4}
      assert Cart.UserCart.whereis(user) not in [nil, old]
      assert Cart.UserCart.lines(user) == held([{@sku_b, 4}])

      allow_cart(user)
      assert checkout(user).status == 202
      assert [%{"sku_id" => @sku_b, "quantity" => 4}] = data!()["lines"]
    end
  end

  describe "a checkout for a user with no cart" do
    test "replies 404 cart_not_found, calls no product, publishes nothing, and creates no cart" do
      serve_reporting(batch())
      user = new_user()

      body = assert_error(checkout(user), 404, "cart_not_found")

      assert body == Cart.CartContract.example!("CartNotFound")
      refute_received {:product_request, _}
      refute_received {:fake_publish, _, _, _, _}
      assert Cart.UserCart.whereis(user) == nil
    end
  end

  describe "a checkout whose cart holds an SKU that product does not resolve" do
    test "replies 422 unknown_sku, listing each missing sku_id" do
      serve_any()
      user = cart([{@sku_a, 2}, {@missing_id, 1}, {sku_id(7), 1}])
      serve(batch())

      body =
        assert_refused(user, 422, "unknown_sku")

      assert body["details"] == Enum.sort([@missing_id, sku_id(7)])
    end

    test "replies 422 unknown_sku when product's items lack the SKUs for any other reason" do
      for {answer, missing} <- [
            {%{@sku_batch | "items" => [], "missing" => []}, [@sku_a, @sku_b]},
            # items hold only an SKU other than the one the Cart lacks.
            {%{batch() | "items" => [hd(batch()["items"])], "missing" => []}, [@sku_b]}
          ] do
        user = cart([{@sku_a, 2}, {@sku_b, 1}])
        serve(answer)

        body = assert_refused(user, 422, "unknown_sku")
        assert body["details"] == Enum.sort(missing)
        serve(batch())
      end
    end
  end

  describe "a checkout whose SKUs carry more than one currency" do
    test "replies 422 mixed_currency" do
      user = cart([{@sku_a, 2}, {@sku_b, 1}])
      serve(batch(%{@sku_b => %{"price" => price(@item_b, %{"currency" => "EUR"})}}))

      body = assert_refused(user, 422, "mixed_currency")
      refute Map.has_key?(body, "details")
    end
  end

  describe "a checkout of more of an SKU than product reports in stock" do
    test "replies 409 insufficient_stock, listing the sku_id of each such line" do
      user = cart([{@sku_a, 4}, {@sku_b, 2}])

      serve(
        batch(%{@sku_a => %{"available_quantity" => 3}, @sku_b => %{"available_quantity" => 1}})
      )

      body = assert_refused(user, 409, "insufficient_stock")

      assert body["details"] == Enum.sort([@sku_a, @sku_b])
    end

    test "lists only the lines that are short" do
      user = cart([{@sku_a, 4}, {@sku_b, 2}])
      serve(batch(%{@sku_a => %{"available_quantity" => 3}}))

      body = assert_refused(user, 409, "insufficient_stock")

      assert body["details"] == [@sku_a]
    end

    test "passes a quantity equal to the available_quantity" do
      user = cart([{@sku_a, 3}, {@sku_b, 1}])

      serve(
        batch(%{@sku_a => %{"available_quantity" => 3}, @sku_b => %{"available_quantity" => 1}})
      )

      assert checkout(user).status == 202
    end

    test "replies 409 for a line of an SKU with no stock, as the SkuBatch example reports" do
      user = cart([{@sku_b, 1}])
      serve(@sku_batch)

      assert_refused(user, 409, "insufficient_stock")
    end
  end

  describe "a checkout to which more than one refusal applies" do
    setup do
      serve_any()
      user = cart([{@sku_a, 5}, {@sku_b, 5}, {@missing_id, 1}])
      {:ok, user: user}
    end

    # Both SKUs are short, and they carry two currencies.
    defp short_and_mixed do
      batch(%{
        @sku_a => %{"available_quantity" => 1},
        @sku_b => %{"available_quantity" => 1, "price" => price(@item_b, %{"currency" => "EUR"})}
      })
    end

    test "replies unknown_sku before mixed_currency and insufficient_stock", %{user: u} do
      serve(short_and_mixed())

      assert assert_refused(u, 422, "unknown_sku")["details"] == [@missing_id]
    end

    test "replies mixed_currency before insufficient_stock", %{user: u} do
      serve(Map.update!(short_and_mixed(), "items", &(&1 ++ [missing_item()])))

      assert_refused(u, 422, "mixed_currency")
    end

    defp missing_item do
      @item_a |> Map.put("sku_id", @missing_id) |> Map.put("available_quantity", @stock)
    end
  end

  describe "a checkout whose call to product fails" do
    for {name, answer} <- [
          {"product answers 500", {:status, 500}},
          {"product answers 401", {:status, 401}},
          {"product refuses the connection", :refused}
        ] do
      test "replies 502 product_unavailable when #{name}" do
        user = cart([{@sku_a, 2}])

        Req.Test.stub(Cart.ProductClient, fn conn ->
          case unquote(Macro.escape(answer)) do
            {:status, status} -> conn |> put_status(status) |> Req.Test.json(%{})
            :refused -> Req.Test.transport_error(conn, :econnrefused)
          end
        end)

        assert_refused(user, 502, "product_unavailable")
      end
    end

    test "replies 502 product_unavailable within the deadline when product never answers" do
      user = cart([{@sku_a, 2}])
      deadline = Application.fetch_env!(:cart, :product_deadline)
      Req.Test.stub(Cart.ProductClient, fn _conn -> Process.sleep(:infinity) end)

      {micros, _} =
        :timer.tc(fn -> assert_refused(user, 502, "product_unavailable") end)

      assert micros >= deadline * 1_000
      assert micros < (deadline + 500) * 1_000
    end
  end

  describe "a checkout whose answer from product is unusable" do
    # The Cart holds both SKUs of the SkuBatch example. Each answer is
    # batch() with an entry removed, duplicated or changed.
    defp unusable(:no_items), do: Map.delete(batch(), "items")
    defp unusable(:items_not_a_list), do: %{batch() | "items" => hd(batch()["items"])}
    defp unusable(:not_an_object), do: batch()["items"]
    defp unusable(:no_sku_id), do: update_second(&Map.delete(&1, "sku_id"))
    defp unusable(:numeric_sku_id), do: update_second(&%{&1 | "sku_id" => 42})
    defp unusable(:element_not_an_object), do: Map.update!(batch(), "items", &(&1 ++ ["x"]))
    defp unusable(:twice), do: Map.update!(batch(), "items", &(&1 ++ [hd(&1)]))
    defp unusable({:entry, fields}), do: batch(%{@sku_b => fields})

    defp update_second(fun), do: Map.update!(batch(), "items", &List.update_at(&1, 1, fun))

    @rules [
      {"a body with no items list", :no_items, "the body has no items list"},
      {"items that are not a list", :items_not_a_list, "the body has no items list"},
      {"a body that is not a JSON object", :not_an_object, "the body has no items list"},
      {"an element of items with no sku_id", :no_sku_id,
       "an element of items has no sku_id string"},
      {"an element of items whose sku_id is a number", :numeric_sku_id,
       "an element of items has no sku_id string"},
      {"an element of items that is not an object", :element_not_an_object,
       "an element of items has no sku_id string"},
      {"one sku_id twice in items", :twice,
       "the sku_id #{@sku_a} appears more than once in items"}
    ]

    @fields [
      {"no shop_id", %{"shop_id" => :absent}, "shop_id"},
      {"no sku_code", %{"sku_code" => :absent}, "sku_code"},
      {"no name", %{"name" => :absent}, "name"},
      {"no price", %{"price" => :absent}, "price"},
      {"a price with no amount", %{"price" => %{"currency" => "GBP"}}, "price.amount"},
      {"a price with no currency", %{"price" => %{"amount" => "24.0000"}}, "price.currency"},
      {"no available_quantity", %{"available_quantity" => :absent}, "available_quantity"},
      {"a shop_id that is not a string", %{"shop_id" => 42}, "shop_id"},
      {"a price that is not an object", %{"price" => "24.0000"}, "price"},
      {"an amount that is not a string", %{"price" => %{"amount" => 24, "currency" => "GBP"}},
       "price.amount"},
      {"an available_quantity that is not an integer", %{"available_quantity" => "3"},
       "available_quantity"},
      {"a description that is not a string", %{"description" => nil}, "description"}
    ]

    @entry_rules for {name, fields, field} <- @fields,
                     do:
                       {"an entry with #{name}", {:entry, fields},
                        "the entry for #{@sku_b} lacks #{field} or holds it with the wrong type"}

    for {name, answer, rule} <- @rules ++ @entry_rules do
      test "replies 502 product_bad_response, and logs the rule, for #{name}" do
        user = cart([{@sku_a, 2}, {@sku_b, 1}])
        serve(unusable(unquote(Macro.escape(answer))))

        log =
          capture_log([level: :warning], fn ->
            assert_refused(user, 502, "product_bad_response")
          end)

        assert [line] =
                 log |> String.split("\n") |> Enum.filter(&(&1 =~ "batchGet answer unusable"))

        assert line =~ "[warning]"
        assert line =~ unquote(rule)
      end
    end

    test "replies product_bad_response before unknown_sku, mixed_currency and insufficient_stock" do
      serve_any()
      user = cart([{@sku_a, 5}, {@sku_b, 5}, {@missing_id, 1}])

      # The answer lacks @missing_id, both SKUs are short and carry two
      # currencies, and the entry for @sku_b has no name.
      serve(
        batch(%{
          @sku_a => %{"available_quantity" => 1},
          @sku_b => %{
            "available_quantity" => 1,
            "price" => price(@item_b, %{"currency" => "EUR"}),
            "name" => :absent
          }
        })
      )

      assert_refused(user, 502, "product_bad_response")
    end

    test "ignores the fields of an entry for an SKU the cart does not hold" do
      user = cart([{@sku_a, 2}])
      serve(batch(%{@sku_b => %{"name" => :absent, "price" => :absent}}))

      assert checkout(user).status == 202
    end
  end

  describe "a checkout that the broker does not confirm" do
    test "replies 502 broker_unavailable when the broker nacks, and leaves the cart unchanged",
         %{control: control} do
      user = cart([{@sku_a, 2}])
      FakeBroker.set(control, :confirm, false)

      assert_broker_unavailable(checkout(user))
      assert_received {:fake_publish, _, _, _, _}
      assert Cart.UserCart.lines(user) == held([{@sku_a, 2}])
    end

    test "replies 502 broker_unavailable when no confirm comes within 5 seconds", %{
      control: control
    } do
      user = cart([{@sku_a, 2}])
      FakeBroker.set(control, :confirm, :timeout)

      assert_broker_unavailable(checkout(user))
      assert_received {:fake_wait, 5_000}
      assert Cart.UserCart.lines(user) == held([{@sku_a, 2}])
    end

    test "replies 502 broker_unavailable when the publish fails", %{control: control} do
      user = cart([{@sku_a, 2}])
      FakeBroker.set(control, :publish, {:error, :blocked})

      assert_broker_unavailable(checkout(user))
      assert Cart.UserCart.lines(user) == held([{@sku_a, 2}])
    end

    test "replies 502 broker_unavailable at once while there is no connection", %{
      control: control
    } do
      user = cart([{@sku_a, 2}])
      FakeBroker.set(control, :connect, {:error, :econnrefused})
      assert_received {:fake_connected, conn}
      Process.exit(conn, :kill)
      Process.sleep(50)

      {micros, conn} = :timer.tc(fn -> checkout(user) end)

      assert_broker_unavailable(conn)
      assert micros < 500_000
      refute_received {:fake_publish, _, _, _, _}
      assert Cart.UserCart.lines(user) == held([{@sku_a, 2}])
    end

    test "replies 502 broker_unavailable when Cart.Broker is not running" do
      user = cart([{@sku_a, 2}])
      stop_supervised!(Cart.Broker)

      assert_broker_unavailable(checkout(user))
      assert Cart.UserCart.lines(user) == held([{@sku_a, 2}])
    end

    test "a later checkout of the same cart publishes a new purchase_id", %{control: control} do
      user = cart([{@sku_a, 2}])
      FakeBroker.set(control, :confirm, false)
      assert_broker_unavailable(checkout(user))
      {first, _message} = published!()

      FakeBroker.set(control, :confirm, true)
      conn = checkout(user)

      assert conn.status == 202
      {second, _message} = published!()
      assert second["data"]["purchase_id"] == body(conn)["purchase_id"]
      assert second["data"]["purchase_id"] != first["data"]["purchase_id"]
      assert second["id"] != first["id"]
    end
  end

  describe "checkouts of one cart at the same time" do
    test "one replies 202 and publishes, and each of the others replies 404 cart_not_found" do
      user = cart([{@sku_a, 2}])
      pid = Cart.UserCart.whereis(user)
      serve_held(batch(), [@sku_a])

      first = Task.async(fn -> checkout(user) end)
      assert_receive {:held, held}, 1_000
      others = for _ <- 1..4, do: Task.async(fn -> checkout(user) end)
      wait_queued(pid, 4)
      send(held, :go)

      conns = Enum.map([first | others], &Task.await/1)
      {[accepted], refused} = Enum.split_with(conns, &(&1.status == 202))

      assert length(refused) == 4
      for conn <- refused, do: assert_error(conn, 404, "cart_not_found")
      {envelope, _message} = published!()
      assert envelope["data"]["purchase_id"] == body(accepted)["purchase_id"]
    end
  end

  describe "an add while a checkout of the same cart runs" do
    test "waits, and lands in the user's next cart when the checkout succeeds" do
      user = cart([{@sku_a, 2}])
      pid = Cart.UserCart.whereis(user)
      serve_held(batch(), [@sku_a])

      checking_out = Task.async(fn -> checkout(user) end)
      assert_receive {:held, held}, 1_000
      adding = Task.async(fn -> add(user, @sku_b, 3) end)
      wait_queued(pid, 1)
      send(held, :go)

      assert Task.await(checking_out).status == 202
      assert Task.await(adding).status == 201

      assert [%{"sku_id" => @sku_a, "quantity" => 2}] = data!()["lines"]
      assert Cart.UserCart.whereis(user) not in [nil, pid]
      assert Cart.UserCart.lines(user) == held([{@sku_b, 3}])
    end

    test "waits, and lands in the same cart when the checkout fails" do
      user = cart([{@sku_a, 2}])
      pid = Cart.UserCart.whereis(user)
      serve_held(batch(%{@sku_a => %{"available_quantity" => 1}}), [@sku_a])

      checking_out = Task.async(fn -> checkout(user) end)
      assert_receive {:held, held}, 1_000
      adding = Task.async(fn -> add(user, @sku_b, 3) end)
      wait_queued(pid, 1)
      send(held, :go)

      assert_error(Task.await(checking_out), 409, "insufficient_stock")
      assert Task.await(adding).status == 201

      refute_received {:fake_publish, _, _, _, _}
      assert Cart.UserCart.whereis(user) == pid
      assert Cart.UserCart.lines(user) == held([{@sku_a, 2}, {@sku_b, 3}])
    end

    test "taken by the cart before the checkout is in the checkout's event" do
      user = cart([{@sku_a, 2}])
      pid = Cart.UserCart.whereis(user)
      test = self()

      # The first checkout holds in its call to product, and then fails for
      # short stock, so the add and a second checkout queue behind it, in
      # that order.
      Req.Test.stub(Cart.ProductClient, fn conn ->
        case requested_ids(conn) do
          [@sku_a] ->
            send(test, {:held, self()})

            receive do
              :go -> Req.Test.json(conn, batch(%{@sku_a => %{"available_quantity" => 1}}))
            end

          _ids ->
            Req.Test.json(conn, batch())
        end
      end)

      first = Task.async(fn -> checkout(user) end)
      assert_receive {:held, held}, 1_000
      adding = Task.async(fn -> add(user, @sku_b, 3) end)
      wait_queued(pid, 1)
      second = Task.async(fn -> checkout(user) end)
      wait_queued(pid, 2)
      send(held, :go)

      assert_error(Task.await(first), 409, "insufficient_stock")
      assert Task.await(adding).status == 201
      assert Task.await(second).status == 202

      assert Enum.map(data!()["lines"], &{&1["sku_id"], &1["quantity"]}) ==
               Enum.sort([{@sku_a, 2}, {@sku_b, 3}])
    end

    test "waits for a checkout longer than 5 seconds, and neither times out nor fails", %{
      control: control
    } do
      user = cart([{@sku_a, 2}])
      pid = Cart.UserCart.whereis(user)
      # The fake holds the confirm, and the broker waits up to 6 seconds for
      # it, so the checkout takes longer than a GenServer call's default wait.
      FakeBroker.set(control, :confirm_delay, 5_300)

      checking_out = Task.async(fn -> checkout(user) end)
      assert_receive {:fake_wait, _}, 1_000
      adding = Task.async(fn -> add(user, @sku_b, 3) end)
      wait_queued(pid, 1)

      assert Task.await(checking_out, 10_000).status == 202
      assert Task.await(adding, 10_000).status == 201
      assert Cart.UserCart.lines(user) == held([{@sku_b, 3}])
    end
  end

  describe "checkout's replies" do
    test "equal the examples in contracts/cart.openapi.yaml" do
      assert body(checkout(new_user())) == Cart.CartContract.example!("CartNotFound")

      serve_any()
      user = cart([{@sku_a, 1}, {@sku_b, 1}, {@missing_id, 1}])
      serve(@sku_batch)

      assert body(checkout(user)) == Cart.CartContract.example!("CheckoutUnknownSku")

      user = cart([{@sku_a, 1}, {@sku_b, 1}])
      serve(@sku_batch)

      assert body(checkout(user)) == Cart.CartContract.example!("InsufficientStock")

      serve(batch(%{@sku_b => %{"price" => price(@item_b, %{"currency" => "EUR"})}}))

      assert body(checkout(user)) == Cart.CartContract.example!("MixedCurrency")

      Req.Test.stub(Cart.ProductClient, &Req.Test.transport_error(&1, :econnrefused))

      assert body(checkout(user)) == Cart.CartContract.example!("ProductUnavailable")

      serve(Map.delete(batch(), "items"))

      assert body(checkout(user)) == Cart.CartContract.example!("ProductBadResponse")

      serve(batch())
      stop_supervised!(Cart.Broker)

      assert body(checkout(user)) == Cart.CartContract.example!("BrokerUnavailable")
    end

    test "the 202's body has the shape of PurchaseSubmittedExample" do
      example = Cart.CartContract.example!("PurchaseSubmittedExample")
      reply = body(checkout(cart([{@sku_a, 1}])))

      assert Map.keys(reply) == Map.keys(example)
      assert example["purchase_id"] =~ @uuidv7
      assert reply["purchase_id"] =~ @uuidv7
    end
  end

  describe "routes other than checkout" do
    test "add publishes nothing" do
      assert add(new_user(), @sku_a, 2).status == 201

      refute_received {:fake_publish, _, _, _, _}
    end

    test "the checkout path that took a cart id replies 404 and publishes nothing" do
      conn = post("/v1/carts/019e8a3c-5d20-7a41-9c3e-2b7f1d6e4a80/checkout")

      assert conn.status == 404
      refute_received {:fake_publish, _, _, _, _}
    end
  end

  # Waits until the process `pid` has `count` messages waiting, the calls that
  # queue behind the one it runs.
  defp wait_queued(pid, count, tries \\ 200) do
    {:message_queue_len, queued} = Process.info(pid, :message_queue_len)

    cond do
      queued >= count -> :ok
      tries == 0 -> flunk("#{queued} of #{count} calls queued at the cart process")
      true -> Process.sleep(2) && wait_queued(pid, count, tries - 1)
    end
  end

  # A lowercase UUIDv7 of its own for each n, which the SkuBatch example does
  # not hold.
  defp sku_id(n) do
    hex = n |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(12, "0")
    "019e0000-0000-7000-8000-" <> hex
  end
end
