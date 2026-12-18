defmodule Cart.CheckoutTest do
  # Checkout publishes through the one named Cart.Broker, which each test
  # starts on the fake, so the tests run alone.
  use ExUnit.Case, async: false

  # A failed publish logs a warning, which Cart.BrokerTest reads.
  @moduletag :capture_log

  import Plug.Test
  import Plug.Conn

  alias Cart.FakeBroker

  @opts Cart.Router.init([])
  @password "test-amqp-password-7c1e"
  @url "amqp://cart:#{@password}@rabbitmq.test:5672"
  @uuidv7 ~r/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
  @sku_id "019df244-fa20-72b6-a1cf-300ff7354d1d"
  # The shop_id of @sku_id in the SkuBatch example that the stubbed product
  # serves.
  @shop_id "shop_42"

  # The product contract's examples, which the fixed data copies (ADR-0015).
  @sku_batch Cart.ProductContract.example!("SkuBatch")
  @shipping_quote Cart.ProductContract.example!("ShippingQuote")

  setup do
    control = FakeBroker.start()

    start_supervised!(
      {Cart.Broker, url: @url, client: {FakeBroker, control}, reconnect_interval: 20}
    )

    wait_connected()
    Req.Test.stub(Cart.ProductClient, &Req.Test.json(&1, @sku_batch))
    {:ok, control: control}
  end

  defp wait_connected(tries \\ 100) do
    cond do
      Cart.Broker.connected?() -> :ok
      tries == 0 -> flunk("Cart.Broker did not connect to the fake")
      true -> Process.sleep(10) && wait_connected(tries - 1)
    end
  end

  defp post_json(path, body \\ nil) do
    conn =
      case body do
        nil ->
          conn(:post, path)

        body ->
          conn(:post, path, JSON.encode!(body))
          |> put_req_header("content-type", "application/json")
      end

    Cart.Router.call(conn, @opts)
  end

  defp checkout_path(user_id), do: "/v1/users/#{user_id}/cart/checkout"

  # A user id no other test uses.
  defp new_user, do: "user-#{System.unique_integer([:positive])}"

  defp checkout(user_id \\ new_user()), do: post_json(checkout_path(user_id))

  defp add(user_id, quantity) do
    conn = post_json("/v1/users/#{user_id}/cart/items", %{sku_id: @sku_id, quantity: quantity})
    assert conn.status == 201
  end

  # Checks out, and returns the response with the message the fake received.
  defp checkout_message do
    conn = checkout()
    assert_received {:fake_publish, exchange, routing_key, payload, properties}

    {conn,
     %{exchange: exchange, routing_key: routing_key, payload: payload, properties: properties}}
  end

  defp data do
    {_conn, message} = checkout_message()
    JSON.decode!(message.payload)["data"]
  end

  defp assert_broker_unavailable(conn) do
    assert conn.status == 502
    assert get_resp_header(conn, "content-type") == ["application/json"]
    assert %{"code" => "broker_unavailable", "message" => message} = JSON.decode!(conn.resp_body)
    assert is_binary(message)
    refute conn.resp_body =~ @password
  end

  describe "checkout after the broker confirms" do
    test "returns 202 with the fixed lowercase UUIDv7 purchase_id" do
      conn = checkout()

      assert conn.status == 202
      assert get_resp_header(conn, "content-type") == ["application/json"]
      assert JSON.decode!(conn.resp_body) == %{"purchase_id" => Cart.Router.purchase_id()}
      assert Cart.Router.purchase_id() =~ @uuidv7
    end

    test "returns the same purchase_id on every call, for a user with a cart and for one without" do
      with_cart = new_user()
      add(with_cart, 2)

      first = JSON.decode!(checkout(with_cart).resp_body)
      again = JSON.decode!(checkout(with_cart).resp_body)
      without_cart = JSON.decode!(checkout().resp_body)

      assert first == %{"purchase_id" => Cart.Router.purchase_id()}
      assert again == first
      assert without_cart == first
    end

    test "leaves the user's cart unchanged, and creates none for a user without one" do
      with_cart = new_user()
      add(with_cart, 2)
      without_cart = new_user()

      assert checkout(with_cart).status == 202
      assert checkout(without_cart).status == 202

      assert Cart.UserCart.lines(with_cart) == %{@sku_id => %{shop_id: @shop_id, quantity: 2}}
      assert Cart.UserCart.whereis(without_cart) == nil
    end

    test "publishes one message, then waits 5 seconds at most for its confirm, before it answers" do
      conn = checkout()

      assert conn.status == 202
      assert_received {:fake_publish, _, _, _, _}
      assert_received {:fake_wait, 5_000}
      refute_received {:fake_publish, _, _, _, _}
    end

    test "publishes to fennel.events with routing key purchase.submitted" do
      {_conn, message} = checkout_message()

      assert message.exchange == "fennel.events"
      assert message.routing_key == "purchase.submitted"
    end

    test "sends no request to product" do
      test = self()

      Req.Test.stub(Cart.ProductClient, fn conn ->
        send(test, :product_request) && Req.Test.json(conn, %{})
      end)

      checkout()

      refute_received :product_request
    end
  end

  describe "the message" do
    test "is persistent JSON of type purchase.submitted, with the envelope id as message_id" do
      {_conn, message} = checkout_message()
      envelope = JSON.decode!(message.payload)

      assert Enum.sort(message.properties) ==
               Enum.sort(
                 persistent: true,
                 content_type: "application/json",
                 type: "purchase.submitted",
                 message_id: envelope["id"]
               )
    end

    test "is an envelope with exactly id, type, occurred_at, version and data" do
      started = DateTime.utc_now()
      {_conn, message} = checkout_message()
      envelope = JSON.decode!(message.payload)

      assert envelope |> Map.keys() |> Enum.sort() == [
               "data",
               "id",
               "occurred_at",
               "type",
               "version"
             ]

      assert envelope["id"] =~ @uuidv7
      assert envelope["type"] == "purchase.submitted"
      assert envelope["version"] === 1
      assert is_map(envelope["data"])

      # RFC 3339 in UTC, with a Z offset.
      assert envelope["occurred_at"] =~
               ~r/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$/

      assert {:ok, occurred_at, 0} = DateTime.from_iso8601(envelope["occurred_at"])
      assert DateTime.compare(occurred_at, started) != :lt
    end

    test "data validates against the purchase.submitted data schema in contracts/events.md" do
      schema = Cart.EventContract.data_schema!("purchase.submitted")
      root = JSV.build!(schema, formats: true)

      assert {:ok, _} = JSV.validate(data(), root)
    end

    test "the schema check rejects data that breaks the contract" do
      # So a pass above means the validator checks the schema, not nothing.
      root = JSV.build!(Cart.EventContract.data_schema!("purchase.submitted"), formats: true)

      bad =
        Map.update!(data(), "lines", fn [line | rest] -> [Map.put(line, "quantity", 0) | rest] end)

      assert {:error, _} = JSV.validate(bad, root)
      assert {:error, _} = JSV.validate(Map.put(data(), "purchase_id", "not-a-uuid"), root)
    end

    test "data.purchase_id is the fixed purchase id that checkout returns" do
      {conn, message} = checkout_message()

      purchase_id = JSON.decode!(message.payload)["data"]["purchase_id"]
      assert purchase_id == Cart.Router.purchase_id()
      assert purchase_id == JSON.decode!(conn.resp_body)["purchase_id"]
    end

    test "data.lines holds the two SKUs of the SkuBatch example, from two shops" do
      lines = data()["lines"]

      expected =
        for sku <- @sku_batch["items"] do
          {sku["sku_id"],
           %{
             "shop_id" => sku["shop_id"],
             "sku_code" => sku["sku_code"],
             "name" => sku["name"],
             "unit_price" => sku["price"]["amount"],
             "currency" => sku["price"]["currency"]
           }}
        end

      assert Enum.map(lines, & &1["sku_id"]) == [
               "019df244-fa20-72b6-a1cf-300ff7354d1d",
               "019dfdbc-4f70-7952-bc65-165ee40433e7"
             ]

      assert Enum.map(lines, & &1["shop_id"]) == ["shop_42", "shop_7"]

      for {line, {sku_id, fields}} <- Enum.zip(lines, expected) do
        assert line["sku_id"] == sku_id
        assert Map.take(line, Map.keys(fields)) == fields
      end
    end

    test "the first line carries its SKU's description" do
      [first | _] = data()["lines"]
      [sku | _] = @sku_batch["items"]

      assert first["description"] == sku["description"]
      assert is_binary(first["description"])
    end

    test "data.shipping is GBP, 3.9500 in total, with one line per SKU from the ShippingQuote example" do
      shipping = data()["shipping"]

      assert shipping["currency"] == "GBP"
      assert shipping["total"] == "3.9500"
      assert shipping["total"] == @shipping_quote["total"]["amount"]

      assert shipping["lines"] ==
               for(
                 line <- @shipping_quote["lines"],
                 do: %{"sku_id" => line["sku_id"], "cost" => line["cost"]["amount"]}
               )

      assert Enum.map(shipping["lines"], & &1["sku_id"]) ==
               Enum.map(data()["lines"], & &1["sku_id"])
    end

    test "every amount in data is a string with exactly four decimal places" do
      data = data()

      amounts =
        [data["shipping"]["total"]] ++
          Enum.map(data["shipping"]["lines"], & &1["cost"]) ++
          Enum.map(data["lines"], & &1["unit_price"])

      assert length(amounts) == 5

      for amount <- amounts do
        assert is_binary(amount)
        assert amount =~ ~r/^-?\d+\.\d{4}$/
      end
    end
  end

  describe "checkout when the broker does not take the message" do
    test "returns 502 broker_unavailable when the broker nacks", %{control: control} do
      FakeBroker.set(control, :confirm, false)

      assert_broker_unavailable(checkout())
    end

    test "returns 502 broker_unavailable for a user with a cart, and leaves the cart unchanged",
         %{control: control} do
      user = new_user()
      add(user, 2)
      FakeBroker.set(control, :confirm, false)

      assert_broker_unavailable(checkout(user))
      assert Cart.UserCart.lines(user) == %{@sku_id => %{shop_id: @shop_id, quantity: 2}}
    end

    test "returns 502 broker_unavailable when no confirm comes within 5 seconds", %{
      control: control
    } do
      FakeBroker.set(control, :confirm, :timeout)

      assert_broker_unavailable(checkout())
      assert_received {:fake_wait, 5_000}
    end

    test "returns 502 broker_unavailable when the publish fails", %{control: control} do
      FakeBroker.set(control, :publish, {:error, :blocked})

      assert_broker_unavailable(checkout())
    end

    test "returns 502 broker_unavailable at once while there is no connection", %{
      control: control
    } do
      FakeBroker.set(control, :connect, {:error, :econnrefused})
      assert_received {:fake_connected, conn}
      Process.exit(conn, :kill)
      Process.sleep(50)

      {micros, conn} = :timer.tc(&checkout/0)

      assert_broker_unavailable(conn)
      assert micros < 500_000
      refute_received {:fake_publish, _, _, _, _}
    end

    test "returns 502 broker_unavailable when Cart.Broker is not running" do
      stop_supervised!(Cart.Broker)

      assert_broker_unavailable(checkout())
    end
  end

  describe "routes other than checkout" do
    test "add publishes nothing and keeps its status and body" do
      conn =
        post_json("/v1/users/#{new_user()}/cart/items", %{sku_id: @sku_id, quantity: 2})

      assert conn.status == 201

      assert JSON.decode!(conn.resp_body) == %{
               "sku_id" => @sku_id,
               "shop_id" => @shop_id,
               "quantity" => 2
             }

      refute_received {:fake_publish, _, _, _, _}
    end

    test "the checkout path that took a cart id replies 404 and publishes nothing" do
      conn = post_json("/v1/carts/019e8a3c-5d20-7a41-9c3e-2b7f1d6e4a80/checkout")

      assert conn.status == 404
      refute_received {:fake_publish, _, _, _, _}
    end
  end
end
