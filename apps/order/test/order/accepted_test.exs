defmodule Order.AcceptedTest do
  use ExUnit.Case, async: true

  @moduletag :capture_log

  import Order.Purchases

  alias Order.{Acceptance, FakeBroker, Orders}

  @uuidv7 ~r/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Order.Repo)

    control = FakeBroker.start()
    name = :"publisher_#{System.unique_integer([:positive])}"

    start_supervised!(
      {Order.Publisher,
       name: name, url: "amqp://order:secret@rabbitmq.test:5672", client: {FakeBroker, control}}
    )

    assert_receive {:fake_connected, _conn}
    wait_connected(name)
    {:ok, control: control, publisher: name}
  end

  defp wait_connected(name, tries \\ 100) do
    cond do
      Order.Publisher.connected?(name) -> :ok
      tries == 0 -> flunk("Order.Publisher did not connect to the fake")
      true -> Process.sleep(10) && wait_connected(name, tries - 1)
    end
  end

  # Creates the Orders of `data` and runs `policy` on them, and returns the
  # purchase_id.
  defp accepted(data \\ data(), policy \\ &Acceptance.policy/1) do
    {:ok, :created} = Orders.create(purchase!(data))
    :ok = Acceptance.run(data["purchase_id"], policy)
    data["purchase_id"]
  end

  # Publishes for `purchase_id`, and returns the messages the fake received,
  # in the order it received them.
  defp published(publisher, purchase_id) do
    assert :ok = Order.Accepted.publish(publisher, purchase_id)
    collect([])
  end

  defp collect(acc) do
    receive do
      {:fake_publish, exchange, routing_key, payload, properties} ->
        collect([
          %{
            exchange: exchange,
            routing_key: routing_key,
            properties: properties,
            envelope: JSON.decode!(payload)
          }
          | acc
        ])
    after
      0 -> Enum.reverse(acc)
    end
  end

  defp by_shop(messages), do: Map.new(messages, &{&1.envelope["data"]["shop_id"], &1})

  describe "line 7: for each accepted Order" do
    test "publishes exactly one message, in one request that waits 5 seconds at most for the confirm",
         %{publisher: publisher} do
      purchase_id = accepted(data() |> add_line("shop_9", 3))
      messages = published(publisher, purchase_id)

      assert messages |> Enum.map(& &1.envelope["data"]["shop_id"]) |> Enum.sort() ==
               ["shop_42", "shop_7", "shop_9"]

      assert_received {:fake_wait, 5_000, _pid}
      refute_received {:fake_wait, _, _}
    end

    test "the order_id is the Order's id, and the purchase_id and shop_id are the Order's",
         %{publisher: publisher} do
      purchase_id = accepted()
      shops = publisher |> published(purchase_id) |> by_shop()

      for {order, _status} <- Orders.of_purchase(purchase_id) do
        data = shops[order.shop_id].envelope["data"]
        assert data["order_id"] == order.id
        assert data["order_id"] =~ @uuidv7
        assert data["purchase_id"] == purchase_id
        assert data["shop_id"] == order.shop_id
      end
    end

    test "the lines hold the sku_id and quantity of each OrderSku of the Order",
         %{publisher: publisher} do
      data = data() |> add_line("shop_42", 4)
      purchase_id = accepted(data)
      shops = publisher |> published(purchase_id) |> by_shop()

      for shop <- ["shop_42", "shop_7"] do
        want =
          for line <- data["lines"], line["shop_id"] == shop do
            %{"sku_id" => line["sku_id"], "quantity" => line["quantity"]}
          end

        assert Enum.sort(shops[shop].envelope["data"]["lines"]) == Enum.sort(want)
      end

      assert length(shops["shop_42"].envelope["data"]["lines"]) == 2
    end

    test "accepted_at and occurred_at both give the time on the Order's accepted row",
         %{publisher: publisher} do
      purchase_id = accepted()
      shops = publisher |> published(purchase_id) |> by_shop()

      for {order, status} <- Orders.of_purchase(purchase_id) do
        assert status.status == :accepted
        envelope = shops[order.shop_id].envelope
        want = DateTime.to_iso8601(status.created_at)

        assert envelope["data"]["accepted_at"] == want
        assert envelope["occurred_at"] == want
        assert {:ok, time, 0} = DateTime.from_iso8601(want)
        assert DateTime.compare(time, status.created_at) == :eq
      end
    end

    test "the envelope is exactly id, type, occurred_at, version and data, with an id of its own",
         %{publisher: publisher} do
      messages = published(publisher, accepted())

      for %{envelope: envelope} <- messages do
        assert envelope |> Map.keys() |> Enum.sort() ==
                 ["data", "id", "occurred_at", "type", "version"]

        assert envelope["id"] =~ @uuidv7
        assert envelope["type"] == "order.accepted"
        assert envelope["version"] === 1
      end

      assert messages |> Enum.map(& &1.envelope["id"]) |> Enum.uniq() |> length() == 2
    end

    test "each data validates against the order.accepted data schema in contracts/events.md",
         %{publisher: publisher} do
      root = JSV.build!(Order.EventContract.data_schema!("order.accepted"), formats: true)
      messages = published(publisher, accepted())
      assert length(messages) == 2

      for message <- messages do
        assert {:ok, _} = JSV.validate(message.envelope["data"], root)
      end

      # So a pass above means the validator checks the schema, not nothing.
      data = hd(messages).envelope["data"]
      assert {:error, _} = JSV.validate(Map.delete(data, "order_id"), root)
      assert {:error, _} = JSV.validate(Map.put(data, "lines", []), root)
      assert {:error, _} = JSV.validate(Map.put(data, "accepted_at", "yesterday"), root)
    end

    test "each is persistent JSON of type order.accepted, with the envelope id as message_id",
         %{publisher: publisher} do
      for message <- published(publisher, accepted()) do
        assert Enum.sort(message.properties) ==
                 Enum.sort(
                   persistent: true,
                   content_type: "application/json",
                   type: "order.accepted",
                   message_id: message.envelope["id"]
                 )
      end
    end

    test "each goes to fennel.events with routing key order.accepted", %{publisher: publisher} do
      for message <- published(publisher, accepted()) do
        assert message.exchange == "fennel.events"
        assert message.routing_key == "order.accepted"
      end
    end
  end

  describe "line 9: an Order the policy rejects" do
    test "has no order.accepted, and the others have theirs", %{publisher: publisher} do
      purchase_id =
        accepted(data(), fn o ->
          if o.shop_id == "shop_7", do: {:reject, "closed"}, else: :accept
        end)

      assert publisher |> published(purchase_id) |> Enum.map(& &1.envelope["data"]["shop_id"]) ==
               ["shop_42"]
    end

    test "a Purchase with no accepted Order publishes nothing, and returns :ok at once",
         %{publisher: publisher} do
      purchase_id = accepted(data(), fn _order -> {:reject, "closed"} end)

      assert published(publisher, purchase_id) == []
      refute_received {:fake_wait, _, _}
    end
  end

  test "line 13: a second publish carries the same data and occurred_at, and a new envelope id",
       %{publisher: publisher} do
    purchase_id = accepted()
    first = publisher |> published(purchase_id) |> by_shop()
    second = publisher |> published(purchase_id) |> by_shop()

    assert Map.keys(first) == Map.keys(second)

    for {shop, message} <- first do
      again = second[shop].envelope
      assert again["data"] == message.envelope["data"]
      assert again["occurred_at"] == message.envelope["occurred_at"]
      assert again["id"] != message.envelope["id"]
    end
  end
end
