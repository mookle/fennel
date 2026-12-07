defmodule Order.AcceptedTest do
  use ExUnit.Case, async: true

  @moduletag :capture_log

  alias Order.FakeBroker

  @uuidv7 ~r/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
  @rfc3339_utc ~r/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$/
  @purchase_id "019e8a3c-7f14-7b92-8d05-6c1a9e3f2b57"

  setup do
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

  # Publishes for @purchase_id, and returns the messages the fake received, in
  # the order it received them.
  defp published(publisher) do
    assert :ok = Order.Accepted.publish(publisher, @purchase_id)
    collect([])
  end

  defp collect(acc) do
    receive do
      {:fake_publish, exchange, routing_key, payload, properties} ->
        collect([
          %{
            exchange: exchange,
            routing_key: routing_key,
            payload: payload,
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

  test "publishes exactly two messages, then waits 5 seconds at most for the confirm of both",
       %{publisher: publisher} do
    messages = published(publisher)

    assert length(messages) == 2
    assert_received {:fake_wait, 5_000, _pid}
    refute_received {:fake_wait, _, _}
  end

  test "line 3: one message is for shop_42 and the other for shop_7", %{publisher: publisher} do
    shops = publisher |> published() |> Enum.map(& &1.envelope["data"]["shop_id"])

    assert Enum.sort(shops) == ["shop_42", "shop_7"]
  end

  test "line 4: each copies the purchase_id it is given", %{publisher: publisher} do
    for message <- published(publisher) do
      assert message.envelope["data"]["purchase_id"] == @purchase_id
    end

    other = "019e9000-0000-7000-8000-000000000001"
    assert :ok = Order.Accepted.publish(publisher, other)

    for message <- collect([]) do
      assert message.envelope["data"]["purchase_id"] == other
    end
  end

  test "line 5: the order_ids differ, and each is a lowercase UUIDv7", %{publisher: publisher} do
    ids = publisher |> published() |> Enum.map(& &1.envelope["data"]["order_id"])

    assert length(Enum.uniq(ids)) == 2
    for id <- ids, do: assert(id =~ @uuidv7)
  end

  test "line 6: each shop's lines are its line of cart's fixed Purchase", %{publisher: publisher} do
    shops = publisher |> published() |> by_shop()

    assert shops["shop_42"].envelope["data"]["lines"] == [
             %{"sku_id" => "019df244-fa20-72b6-a1cf-300ff7354d1d", "quantity" => 1}
           ]

    assert shops["shop_7"].envelope["data"]["lines"] == [
             %{"sku_id" => "019dfdbc-4f70-7952-bc65-165ee40433e7", "quantity" => 2}
           ]
  end

  test "line 7: each data validates against the order.accepted data schema in contracts/events.md",
       %{publisher: publisher} do
    root = JSV.build!(Order.EventContract.data_schema!("order.accepted"), formats: true)

    for message <- published(publisher) do
      assert {:ok, _} = JSV.validate(message.envelope["data"], root)
    end
  end

  test "line 7: the schema check rejects data that breaks the contract", %{publisher: publisher} do
    # So a pass above means the validator checks the schema, not nothing.
    root = JSV.build!(Order.EventContract.data_schema!("order.accepted"), formats: true)
    [message | _] = published(publisher)
    data = message.envelope["data"]

    assert {:error, _} = JSV.validate(Map.delete(data, "order_id"), root)
    assert {:error, _} = JSV.validate(Map.put(data, "lines", []), root)
    assert {:error, _} = JSV.validate(Map.put(data, "accepted_at", "yesterday"), root)
  end

  test "line 8: each body is an envelope with exactly id, type, occurred_at, version and data",
       %{publisher: publisher} do
    started = DateTime.utc_now()
    messages = published(publisher)

    for %{envelope: envelope} <- messages do
      assert envelope |> Map.keys() |> Enum.sort() == [
               "data",
               "id",
               "occurred_at",
               "type",
               "version"
             ]

      assert envelope["id"] =~ @uuidv7
      assert envelope["type"] == "order.accepted"
      assert envelope["version"] === 1

      for field <- [envelope["occurred_at"], envelope["data"]["accepted_at"]] do
        assert field =~ @rfc3339_utc
        assert {:ok, time, 0} = DateTime.from_iso8601(field)
        assert DateTime.compare(time, started) != :lt
      end
    end

    assert messages |> Enum.map(& &1.envelope["id"]) |> Enum.uniq() |> length() == 2
  end

  test "line 9: each is persistent JSON of type order.accepted, with the envelope id as message_id",
       %{publisher: publisher} do
    for message <- published(publisher) do
      assert Enum.sort(message.properties) ==
               Enum.sort(
                 persistent: true,
                 content_type: "application/json",
                 type: "order.accepted",
                 message_id: message.envelope["id"]
               )
    end
  end

  test "line 10: each goes to fennel.events with routing key order.accepted",
       %{publisher: publisher} do
    for message <- published(publisher) do
      assert message.exchange == "fennel.events"
      assert message.routing_key == "order.accepted"
    end
  end

  test "the fixed ids are the same on every publish", %{publisher: publisher} do
    ids = fn ->
      publisher
      |> published()
      |> Enum.map(&{&1.envelope["id"], &1.envelope["data"]["order_id"]})
    end

    assert ids.() == ids.()
  end
end
