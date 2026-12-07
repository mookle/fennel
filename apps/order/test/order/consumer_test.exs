defmodule Order.ConsumerTest do
  # The tests read the log, which every test writes to.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Order.{FakeAckClient, FakeBroker}

  @moduletag :capture_log

  @purchase_id "019e9a00-1111-7222-8333-444455556666"
  @event_id "019e9a00-aaaa-7bbb-8ccc-ddddeeeeffff"

  setup do
    control = FakeBroker.start()
    suffix = System.unique_integer([:positive])
    publisher = :"publisher_#{suffix}"
    pipeline = :"consumer_#{suffix}"

    start_supervised!(
      {Order.Publisher,
       name: publisher,
       url: "amqp://order:secret@rabbitmq.test:5672",
       client: {FakeBroker, control},
       reconnect_interval: 20}
    )

    assert_receive {:fake_connected, conn}
    wait_connected(publisher)

    start_supervised!(
      {Order.Consumer,
       name: pipeline, publisher: publisher, producer: {Broadway.DummyProducer, []}}
    )

    {:ok, control: control, pipeline: pipeline, conn: conn}
  end

  defp wait_connected(name, tries \\ 100) do
    cond do
      Order.Publisher.connected?(name) -> :ok
      tries == 0 -> flunk("Order.Publisher did not connect to the fake")
      true -> Process.sleep(10) && wait_connected(name, tries - 1)
    end
  end

  defp envelope(overrides \\ %{}) do
    Map.merge(
      %{
        "id" => @event_id,
        "type" => "purchase.submitted",
        "occurred_at" => "2026-12-07T10:20:30Z",
        "version" => 1,
        "data" => %{"purchase_id" => @purchase_id, "lines" => []}
      },
      overrides
    )
  end

  # Sends `body` through the pipeline, with the broadway_rabbitmq producer's
  # own acknowledger, and returns the ref its ack or reject carries.
  defp deliver(pipeline, body) do
    Broadway.test_message(pipeline, body, acknowledger: FakeAckClient.acknowledger(7))
  end

  defp publishes do
    receive do
      {:fake_publish, exchange, routing_key, payload, _properties} ->
        [{exchange, routing_key, JSON.decode!(payload)} | publishes()]
    after
      0 -> []
    end
  end

  describe "a valid message" do
    test "line 2: publishes two order.accepted messages that carry its purchase_id", %{
      pipeline: pipeline
    } do
      ref = deliver(pipeline, JSON.encode!(envelope()))
      assert_receive {:fake_ack, ^ref, 7}

      messages = publishes()
      assert length(messages) == 2

      for {exchange, routing_key, body} <- messages do
        assert exchange == "fennel.events"
        assert routing_key == "order.accepted"
        assert body["data"]["purchase_id"] == @purchase_id
      end

      assert messages |> Enum.map(fn {_, _, b} -> b["data"]["shop_id"] end) |> Enum.sort() ==
               ["shop_42", "shop_7"]
    end

    test "publishes the same two whatever lines the Purchase holds", %{pipeline: pipeline} do
      data = %{"purchase_id" => @purchase_id, "lines" => [%{"shop_id" => "shop_1"}]}
      ref = deliver(pipeline, JSON.encode!(envelope(%{"data" => data})))
      assert_receive {:fake_ack, ^ref, 7}

      assert publishes() |> Enum.map(fn {_, _, b} -> b["data"]["shop_id"] end) |> Enum.sort() ==
               ["shop_42", "shop_7"]
    end

    test "line 11: acks once the broker has confirmed both messages, and not before", %{
      pipeline: pipeline,
      control: control
    } do
      FakeBroker.set(control, :confirm, :hold)
      ref = deliver(pipeline, JSON.encode!(envelope()))

      assert_receive {:fake_wait, 5_000, waiter}
      assert length(publishes()) == 2
      refute_receive {:fake_ack, ^ref, _}, 200
      refute_received {:fake_reject, ^ref, _, _}

      send(waiter, {:fake_release, true})

      assert_receive {:fake_ack, ^ref, 7}
      refute_received {:fake_reject, ^ref, _, _}
    end

    test "line 12: logs the message once at info level, with its id, type and purchase_id", %{
      pipeline: pipeline
    } do
      log =
        capture_log([level: :info], fn ->
          ref = deliver(pipeline, JSON.encode!(envelope()))
          assert_receive {:fake_ack, ^ref, 7}
        end)

      lines = log |> String.split("\n") |> Enum.filter(&(&1 =~ @purchase_id))

      assert [line] = lines
      assert line =~ "[info]"
      assert line =~ @event_id
      assert line =~ "purchase.submitted"
    end
  end

  describe "a message that is not a valid message" do
    for {name, body} <- [
          {"a body that is not JSON", "not json"},
          {"JSON that is not an object", "[1, 2]"},
          {"another type", :other_type},
          {"no type", :no_type},
          {"no data", :no_data},
          {"no purchase_id", :no_purchase_id},
          {"a purchase_id that is not a string", :number_purchase_id}
        ] do
      test "line 13: #{name} is logged once as a warning, publishes nothing and is rejected without requeue",
           %{pipeline: pipeline} do
        body =
          case unquote(body) do
            :other_type -> JSON.encode!(envelope(%{"type" => "order.accepted"}))
            :no_type -> JSON.encode!(Map.delete(envelope(), "type"))
            :no_data -> JSON.encode!(Map.delete(envelope(), "data"))
            :no_purchase_id -> JSON.encode!(envelope(%{"data" => %{"lines" => []}}))
            :number_purchase_id -> JSON.encode!(envelope(%{"data" => %{"purchase_id" => 42}}))
            text -> text
          end

        log =
          capture_log([level: :info], fn ->
            ref = deliver(pipeline, body)
            assert_receive {:fake_reject, ^ref, 7, opts}
            assert opts[:requeue] == false
            refute_received {:fake_ack, ^ref, _}
          end)

        refute_received {:fake_publish, _, _, _, _}
        refute_received {:fake_wait, _, _}

        lines =
          log |> String.split("\n") |> Enum.filter(&(&1 =~ "not a valid purchase.submitted"))

        assert [line] = lines
        assert line =~ "[warning]"
        refute log =~ "[info]"
      end
    end
  end

  describe "a publish that fails" do
    test "line 14: a nack returns the message to the queue with a requeue", %{
      pipeline: pipeline,
      control: control
    } do
      FakeBroker.set(control, :confirm, false)
      ref = deliver(pipeline, JSON.encode!(envelope()))

      assert_receive {:fake_reject, ^ref, 7, opts}
      assert opts[:requeue] == true
      refute_received {:fake_ack, ^ref, _}
    end

    test "line 14: no confirm within 5 seconds returns the message to the queue with a requeue",
         %{pipeline: pipeline, control: control} do
      FakeBroker.set(control, :confirm, :timeout)
      ref = deliver(pipeline, JSON.encode!(envelope()))

      assert_receive {:fake_wait, 5_000, _}
      assert_receive {:fake_reject, ^ref, 7, opts}
      assert opts[:requeue] == true
      refute_received {:fake_ack, ^ref, _}
    end

    test "a failed publish returns the message to the queue with a requeue", %{
      pipeline: pipeline,
      control: control
    } do
      FakeBroker.set(control, :publish, {:error, :blocked})
      ref = deliver(pipeline, JSON.encode!(envelope()))

      assert_receive {:fake_reject, ^ref, 7, opts}
      assert opts[:requeue] == true
    end

    test "no connection for 5 seconds returns the message to the queue with a requeue", %{
      pipeline: pipeline,
      control: control,
      conn: conn
    } do
      FakeBroker.set(control, :connect, {:error, :econnrefused})
      Process.exit(conn, :kill)
      Process.sleep(50)

      ref = deliver(pipeline, JSON.encode!(envelope()))

      assert_receive {:fake_reject, ^ref, 7, opts}, 6_000
      assert opts[:requeue] == true
      refute_received {:fake_publish, _, _, _, _}
    end

    test "the failure is logged once, at warning level, with the reason", %{
      pipeline: pipeline,
      control: control
    } do
      FakeBroker.set(control, :confirm, false)

      log =
        capture_log([level: :info], fn ->
          ref = deliver(pipeline, JSON.encode!(envelope()))
          assert_receive {:fake_reject, ^ref, 7, _}
        end)

      assert [line] = log |> String.split("\n") |> Enum.filter(&(&1 =~ "failed"))
      assert line =~ "[warning]"
      assert line =~ "nack"
    end
  end

  test "the producer acks on success and requeues on failure by default" do
    options = Order.Consumer.producer_options()

    assert options[:on_success] == :ack
    assert options[:on_failure] == :reject_and_requeue
    assert options[:queue] == "order.purchase.submitted"
  end

  test "the producer declares and binds nothing (ADR-0034)" do
    options = Order.Consumer.producer_options()

    refute Keyword.has_key?(options, :declare)
    refute Keyword.has_key?(options, :bindings)
    refute Keyword.has_key?(options, :after_connect)
  end

  test "the producer options hold no URL" do
    Application.put_env(:order, :amqp_url, "amqp://order:hidden-pw@rabbitmq:5672")
    on_exit(fn -> Application.delete_env(:order, :amqp_url) end)

    refute inspect(Order.Consumer.producer_options()) =~ "hidden-pw"
    assert Keyword.fetch!(Order.Consumer.producer_options(), :url).() =~ "hidden-pw"
  end
end
