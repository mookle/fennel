defmodule Order.ConsumerTest do
  # The tests read the log, which every test writes to, and the pipeline
  # shares the test's database connection.
  use ExUnit.Case, async: false

  import Ecto.Query
  import ExUnit.CaptureLog
  import Order.Purchases

  alias Order.{FakeAckClient, FakeBroker, Orders, Repo}
  alias Order.Schema.{OrderSku, OrderStatusHistory, ProcessedEvent}

  @moduletag :capture_log

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
    Ecto.Adapters.SQL.Sandbox.mode(Repo, {:shared, self()})

    control = FakeBroker.start()
    suffix = System.unique_integer([:positive])
    publisher = :"publisher_#{suffix}"

    start_supervised!(
      {Order.Publisher,
       name: publisher,
       url: "amqp://order:secret@rabbitmq.test:5672",
       client: {FakeBroker, control},
       reconnect_interval: 20}
    )

    assert_receive {:fake_connected, conn}
    wait_connected(publisher)

    {:ok, control: control, publisher: publisher, pipeline: start_pipeline(publisher), conn: conn}
  end

  # Each pipeline has a lifeline of its own, so a test can stop it as
  # SIGTERM would. It starts after the pipeline, as in Order.Application, so
  # it stops first when the test ends, and a pipeline that waits for the
  # database stops at once.
  defp start_pipeline(publisher, opts \\ []) do
    name = :"consumer_#{System.unique_integer([:positive])}"
    lifeline = Keyword.get_lazy(opts, :lifeline, fn -> :"lifeline_#{name}" end)

    start_supervised!(
      {Order.Consumer,
       [
         name: name,
         publisher: publisher,
         producer: {Broadway.DummyProducer, []},
         lifeline: lifeline
       ] ++ opts},
      id: name
    )

    unless Keyword.has_key?(opts, :lifeline), do: start_lifeline(lifeline)
    name
  end

  defp start_lifeline(name \\ :"lifeline_#{System.unique_integer([:positive])}") do
    start_supervised!({Order.Consumer.Lifeline, name: name}, id: name)
    name
  end

  defp wait_connected(name, tries \\ 100) do
    cond do
      Order.Publisher.connected?(name) -> :ok
      tries == 0 -> flunk("Order.Publisher did not connect to the fake")
      true -> Process.sleep(10) && wait_connected(name, tries - 1)
    end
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

  defp shops(messages), do: messages |> Enum.map(fn {_, _, b} -> b["data"]["shop_id"] end)

  # Every row stored for the Purchase.
  defp stored(purchase_id) do
    orders = Enum.map(Orders.of_purchase(purchase_id), &elem(&1, 0))
    ids = Enum.map(orders, & &1.id)

    %{
      orders: orders,
      skus: Repo.all(from(s in OrderSku, where: s.order_id in ^ids)),
      statuses:
        Repo.all(from(h in OrderStatusHistory, where: h.order_id in ^ids, order_by: h.created_at)),
      processed: Repo.all(from(p in ProcessedEvent, where: p.purchase_id == ^purchase_id))
    }
  end

  defp latest_statuses(purchase_id) do
    purchase_id |> Orders.of_purchase() |> Enum.map(fn {o, s} -> {o.shop_id, s.status} end)
  end

  describe "a valid message" do
    test "lines 1 and 7: publishes one order.accepted for each shop of the Purchase, and acks",
         %{pipeline: pipeline} do
      data = data() |> add_line("shop_9", 3)
      ref = deliver(pipeline, body(data))
      assert_receive {:fake_ack, ^ref, 7}

      messages = publishes()
      assert messages |> shops() |> Enum.sort() == ["shop_42", "shop_7", "shop_9"]

      for {exchange, routing_key, body} <- messages do
        assert exchange == "fennel.events"
        assert routing_key == "order.accepted"
        assert body["data"]["purchase_id"] == data["purchase_id"]
      end

      orders = Orders.of_purchase(data["purchase_id"])

      assert Enum.sort(Enum.map(messages, fn {_, _, b} -> b["data"]["order_id"] end)) ==
               Enum.sort(Enum.map(orders, fn {o, _} -> o.id end))

      assert latest_statuses(data["purchase_id"]) ==
               [{"shop_42", :accepted}, {"shop_7", :accepted}, {"shop_9", :accepted}]
    end

    test "line 8: acks once the broker has confirmed every order.accepted, and not before", %{
      pipeline: pipeline,
      control: control
    } do
      FakeBroker.set(control, :confirm, :hold)
      ref = deliver(pipeline, body())

      assert_receive {:fake_wait, 5_000, waiter}
      assert length(publishes()) == 2
      refute_receive {:fake_ack, ^ref, _}, 200
      refute_received {:fake_reject, ^ref, _, _}

      send(waiter, {:fake_release, true})

      assert_receive {:fake_ack, ^ref, 7}
      refute_received {:fake_reject, ^ref, _, _}
    end

    test "logs the message once at info level, with its id, type and purchase_id", %{
      pipeline: pipeline
    } do
      envelope = envelope()
      purchase_id = envelope["data"]["purchase_id"]

      log =
        capture_log([level: :info], fn ->
          ref = deliver(pipeline, JSON.encode!(envelope))
          assert_receive {:fake_ack, ^ref, 7}
        end)

      lines = log |> String.split("\n") |> Enum.filter(&(&1 =~ purchase_id))

      assert [line] = lines
      assert line =~ "[info]"
      assert line =~ envelope["id"]
      assert line =~ "purchase.submitted"
    end
  end

  describe "line 9: a policy that rejects" do
    test "an Order it rejects gets no order.accepted, and the others get theirs",
         %{publisher: publisher} do
      pipeline =
        start_pipeline(publisher,
          policy: fn o -> if o.shop_id == "shop_7", do: {:reject, "closed"}, else: :accept end
        )

      data = data()
      ref = deliver(pipeline, body(data))
      assert_receive {:fake_ack, ^ref, 7}

      assert shops(publishes()) == ["shop_42"]

      assert latest_statuses(data["purchase_id"]) == [
               {"shop_42", :accepted},
               {"shop_7", :rejected}
             ]
    end

    test "when it rejects every Order, publishes nothing and acks", %{publisher: publisher} do
      pipeline = start_pipeline(publisher, policy: fn _order -> {:reject, "closed"} end)

      ref = deliver(pipeline, body())
      assert_receive {:fake_ack, ^ref, 7}

      assert publishes() == []
      refute_received {:fake_wait, _, _}
    end
  end

  describe "a redelivery" do
    test "line 13: publishes the order.accepted of each accepted Order again, with the same data",
         %{pipeline: pipeline} do
      body = body()
      first = deliver(pipeline, body)
      assert_receive {:fake_ack, ^first, 7}
      before = publishes()

      second = deliver(pipeline, body)
      assert_receive {:fake_ack, ^second, 7}
      again = publishes()

      assert length(before) == 2

      by_shop = fn messages ->
        Map.new(messages, fn {_, _, b} -> {b["data"]["shop_id"], b} end)
      end

      before = by_shop.(before)
      again = by_shop.(again)

      assert Map.keys(again) == Map.keys(before)

      for {shop, envelope} <- before do
        assert again[shop]["data"] == envelope["data"]
        assert again[shop]["occurred_at"] == envelope["occurred_at"]
        assert again[shop]["id"] != envelope["id"]
      end
    end

    test "line 11: stores nothing, though its lines differ", %{pipeline: pipeline} do
      data = data()
      first = deliver(pipeline, body(data))
      assert_receive {:fake_ack, ^first, 7}
      before = stored(data["purchase_id"])
      publishes()

      changed = data |> add_line("shop_9", 2) |> edit([{:put, ["lines", 0, "quantity"], 5}])
      second = deliver(pipeline, body(changed))
      assert_receive {:fake_ack, ^second, 7}

      assert stored(data["purchase_id"]) == before
      assert publishes() |> shops() |> Enum.sort() == ["shop_42", "shop_7"]
    end

    test "line 12: accepts each Order still placed, and publishes its order.accepted", %{
      pipeline: pipeline
    } do
      # A crash between creation and acceptance leaves the Orders placed.
      data = data()
      {:ok, :created} = Orders.create(purchase!(data))

      ref = deliver(pipeline, body(data))
      assert_receive {:fake_ack, ^ref, 7}

      assert latest_statuses(data["purchase_id"]) == [
               {"shop_42", :accepted},
               {"shop_7", :accepted}
             ]

      assert publishes() |> shops() |> Enum.sort() == ["shop_42", "shop_7"]
    end

    test "after a failed publish, publishes the order.accepted the first delivery lost", %{
      pipeline: pipeline,
      control: control
    } do
      body = body()
      FakeBroker.set(control, :confirm, false)
      first = deliver(pipeline, body)
      assert_receive {:fake_reject, ^first, 7, [requeue: true]}
      publishes()

      FakeBroker.set(control, :confirm, true)
      second = deliver(pipeline, body)
      assert_receive {:fake_ack, ^second, 7}
      assert publishes() |> shops() |> Enum.sort() == ["shop_42", "shop_7"]
    end
  end

  describe "line 14: a message that is not valid" do
    for {name, edits} <- [
          {"a purchase.submitted with no lines", [{:delete, ["data", "lines"]}]},
          {"a line with no shop_id", [{:delete, ["data", "lines", 0, "shop_id"]}]},
          {"a quantity of 0", [{:put, ["data", "lines", 0, "quantity"], 0}]},
          {"an amount with two places", [{:put, ["data", "lines", 0, "unit_price"], "24.00"}]},
          {"a line with no shipping entry", [{:delete, ["data", "shipping", "lines", 1]}]},
          {"another type", [{:put, ["type"], "order.accepted"}]},
          {"no type", [{:delete, ["type"]}]},
          {"no data", [{:delete, ["data"]}]},
          {"data that is not an object", [{:put, ["data"], [1]}]},
          {"no purchase_id", [{:delete, ["data", "purchase_id"]}]},
          {"a purchase_id that is not a string", [{:put, ["data", "purchase_id"], 42}]},
          {"a body that is not JSON", :not_json},
          {"JSON that is not an object", :not_object}
        ] do
      test "#{name} is logged once as a warning, stores and publishes nothing, and is rejected without requeue",
           %{pipeline: pipeline} do
        envelope = envelope()
        purchase_id = envelope["data"]["purchase_id"]

        body =
          case unquote(Macro.escape(edits)) do
            :not_json -> "not json"
            :not_object -> "[1, 2]"
            edits -> JSON.encode!(edit(envelope, edits))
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
        assert stored(purchase_id) == %{orders: [], skus: [], statuses: [], processed: []}

        lines =
          log |> String.split("\n") |> Enum.filter(&(&1 =~ "not a valid purchase.submitted"))

        assert [line] = lines
        assert line =~ "[warning]"
        assert line =~ "body: "
        refute log =~ "[info]"
      end
    end

    test "the log line names the first check that fails, and holds the first 200 bytes of the body",
         %{pipeline: pipeline} do
      body = JSON.encode!(edit(envelope(), [{:delete, ["data", "lines", 1, "shop_id"]}]))

      log =
        capture_log([level: :info], fn ->
          ref = deliver(pipeline, body)
          assert_receive {:fake_reject, ^ref, 7, _}
        end)

      assert log =~ "data.lines[1].shop_id is missing"
      assert log =~ inspect(binary_part(body, 0, 200))
      assert log =~ "(#{byte_size(body)} bytes in all)"
    end
  end

  describe "line 5: a write that fails" do
    test "returns the message to the queue with a requeue, and stores and publishes nothing",
         %{pipeline: pipeline} do
      # Postgres refuses a NUL character in text.
      data = edit(data(), [{:put, ["lines", 1, "description"], "a wrap\u0000set"}])

      ref = deliver(pipeline, body(data))

      assert_receive {:fake_reject, ^ref, 7, opts}
      assert opts[:requeue] == true
      refute_received {:fake_ack, ^ref, _}
      refute_received {:fake_publish, _, _, _, _}
      assert stored(data["purchase_id"]) == %{orders: [], skus: [], statuses: [], processed: []}
    end
  end

  # A check of the database that the test drives. Each call sends
  # {:checked, start_ms} to the test, waits `delay` milliseconds, and returns
  # what the agent holds: :unavailable until the test puts :ok there.
  defp driven_check(delay \\ 0) do
    {:ok, agent} = Agent.start_link(fn -> :unavailable end)
    test = self()

    check = fn ->
      send(test, {:checked, System.monotonic_time(:millisecond)})
      Process.sleep(delay)
      Agent.get(agent, & &1)
    end

    {check, fn result -> Agent.update(agent, fn _ -> result end) end}
  end

  # Postgres refuses a NUL character in text, so every write of the Purchase
  # fails.
  defp failing_data, do: edit(data(), [{:put, ["lines", 1, "description"], "a wrap\u0000set"}])

  defp checks do
    receive do
      {:checked, at} -> [at | checks()]
    after
      0 -> []
    end
  end

  describe "a database failure with the database unreachable" do
    test "holds the message, neither acked nor rejected, until a check succeeds, then requeues it",
         %{publisher: publisher} do
      {check, set} = driven_check()
      pipeline = start_pipeline(publisher, check: check, check_interval: 50)
      before = Process.whereis(pipeline)

      ref = deliver(pipeline, body(failing_data()))

      # The check straight after the failure, and several during the wait.
      assert_receive {:checked, _}
      assert_receive {:checked, _}
      assert_receive {:checked, _}
      refute_received {:fake_ack, ^ref, _}
      refute_received {:fake_reject, ^ref, _, _}

      set.(:ok)

      assert_receive {:fake_reject, ^ref, 7, [requeue: true]}
      refute_received {:fake_ack, ^ref, _}

      # It handles the next message without a restart.
      next = deliver(pipeline, body())
      assert_receive {:fake_ack, ^next, 7}
      assert Process.whereis(pipeline) == before
    end

    test "checks the database 2 seconds after each check ends, by default" do
      assert Order.Consumer.check_interval() == 2_000
    end

    test "starts each check the interval after the last check ends", %{publisher: publisher} do
      {check, set} = driven_check(100)
      pipeline = start_pipeline(publisher, check: check, check_interval: 200)

      ref = deliver(pipeline, body(failing_data()))

      starts =
        for _ <- 1..4 do
          assert_receive {:checked, at}, 2_000
          at
        end

      set.(:ok)
      assert_receive {:fake_reject, ^ref, 7, [requeue: true]}, 2_000

      # Each check takes 100 ms, and the pause after it is 200 ms.
      for [a, b] <- Enum.chunk_every(starts, 2, 1, :discard) do
        assert b - a >= 300
        assert b - a < 1_000
      end
    end

    test "handles no other message during the wait, and handles it once the wait ends",
         %{publisher: publisher} do
      {check, set} = driven_check()
      pipeline = start_pipeline(publisher, check: check, check_interval: 50)

      first = deliver(pipeline, body(failing_data()))
      assert_receive {:checked, _}

      data = data()
      second = deliver(pipeline, body(data))

      # Several checks pass while the second message waits.
      assert_receive {:checked, _}
      assert_receive {:checked, _}
      refute_received {:fake_ack, ^second, _}
      refute_received {:fake_reject, ^second, _, _}
      assert stored(data["purchase_id"]).orders == []
      assert publishes() == []

      set.(:ok)

      assert_receive {:fake_reject, ^first, 7, [requeue: true]}
      assert_receive {:fake_ack, ^second, 7}
      assert length(stored(data["purchase_id"]).orders) == 2
    end

    test "logs the start of the wait once at warning level, and its end once at info level",
         %{publisher: publisher} do
      {check, set} = driven_check()
      pipeline = start_pipeline(publisher, check: check, check_interval: 20)
      data = failing_data()

      log =
        capture_log([level: :info], fn ->
          ref = deliver(pipeline, body(data))

          # Many failed checks pass during the wait.
          for _ <- 1..6, do: assert_receive({:checked, _})

          set.(:ok)
          assert_receive {:fake_reject, ^ref, 7, [requeue: true]}
        end)

      lines =
        log
        |> String.split("\n")
        |> Enum.filter(&(&1 =~ "[warning]" or &1 =~ "[info]" or &1 =~ "[error]"))
        |> Enum.reject(&(&1 =~ "consumed id="))

      assert [start, back] = lines
      assert start =~ "[warning]"
      assert start =~ "waits for the database"
      assert start =~ data["purchase_id"]
      # The reason: the failure of the write.
      assert start =~ "Postgrex.Error"
      assert back =~ "[info]"
      assert back =~ "the database answers again"
      assert back =~ data["purchase_id"]
    end

    test "on SIGTERM, ends the wait at once and requeues the message", %{publisher: publisher} do
      {check, _set} = driven_check()
      lifeline = start_lifeline()

      pipeline =
        start_pipeline(publisher, check: check, check_interval: 10_000, lifeline: lifeline)

      log =
        capture_log([level: :info], fn ->
          ref = deliver(pipeline, body(failing_data()))
          assert_receive {:checked, _}
          refute_receive {:fake_reject, ^ref, _, _}, 100

          {micros, _} =
            :timer.tc(fn ->
              :ok = stop_supervised(lifeline)
              assert_receive {:fake_reject, ^ref, 7, [requeue: true]}, 1_000
            end)

          assert micros < 500_000
          refute_received {:fake_ack, ^ref, _}
        end)

      assert log =~ "stops waiting for the database, because order is shutting down"
    end

    test "on SIGTERM during a check that hangs, ends the wait at once", %{publisher: publisher} do
      {check, _set} = driven_check(:infinity)
      lifeline = start_lifeline()
      pipeline = start_pipeline(publisher, check: check, check_interval: 10, lifeline: lifeline)

      ref = deliver(pipeline, body(failing_data()))
      assert_receive {:checked, _}
      refute_receive {:fake_reject, ^ref, _, _}, 100

      :ok = stop_supervised(lifeline)
      assert_receive {:fake_reject, ^ref, 7, [requeue: true]}, 500
    end

    test "once order is shutting down, a failure starts no wait, and requeues the message at once",
         %{publisher: publisher} do
      {check, _set} = driven_check()
      lifeline = start_lifeline()

      pipeline =
        start_pipeline(publisher, check: check, check_interval: 10_000, lifeline: lifeline)

      :ok = stop_supervised(lifeline)

      ref = deliver(pipeline, body(failing_data()))

      assert_receive {:fake_reject, ^ref, 7, [requeue: true]}, 500
      assert checks() == []
    end
  end

  describe "a shutdown" do
    test "after a database failure, requeues each later message without a read or a write",
         %{publisher: publisher} do
      {check, _set} = driven_check()
      lifeline = start_lifeline()

      pipeline =
        start_pipeline(publisher, check: check, check_interval: 10_000, lifeline: lifeline)

      first = deliver(pipeline, body(failing_data()))
      assert_receive {:checked, _}
      :ok = stop_supervised(lifeline)
      assert_receive {:fake_reject, ^first, 7, [requeue: true]}

      data = data()
      second = deliver(pipeline, body(data))

      assert_receive {:fake_reject, ^second, 7, [requeue: true]}
      refute_received {:fake_ack, ^second, _}
      assert stored(data["purchase_id"]) == %{orders: [], skus: [], statuses: [], processed: []}
      assert publishes() == []
      assert checks() == []
    end

    test "with no database failure, handles each message it still gets", %{publisher: publisher} do
      lifeline = start_lifeline()
      pipeline = start_pipeline(publisher, lifeline: lifeline)
      :ok = stop_supervised(lifeline)

      data = data()
      ref = deliver(pipeline, body(data))

      assert_receive {:fake_ack, ^ref, 7}
      assert length(stored(data["purchase_id"]).orders) == 2
    end
  end

  describe "a database failure with the database reachable" do
    test "checks the database once, and requeues the message at once", %{publisher: publisher} do
      {check, set} = driven_check()
      set.(:ok)
      pipeline = start_pipeline(publisher, check: check, check_interval: 10_000)
      data = failing_data()

      log =
        capture_log([level: :info], fn ->
          ref = deliver(pipeline, body(data))
          assert_receive {:fake_reject, ^ref, 7, [requeue: true]}, 1_000
        end)

      assert length(checks()) == 1
      refute log =~ "waits for the database"
      # Broadway logs the exception, as it did before the wait.
      assert log =~ "[error]"
      assert log =~ "Postgrex.Error"
    end
  end

  describe "line 8: a publish that fails" do
    test "checks no database and does not wait", %{publisher: publisher, control: control} do
      {check, _set} = driven_check()
      pipeline = start_pipeline(publisher, check: check, check_interval: 10_000)
      FakeBroker.set(control, :confirm, false)

      ref = deliver(pipeline, body())

      assert_receive {:fake_reject, ^ref, 7, [requeue: true]}, 1_000
      assert checks() == []
    end

    test "a nack returns the message to the queue with a requeue, and the stored rows stay", %{
      pipeline: pipeline,
      control: control
    } do
      FakeBroker.set(control, :confirm, false)
      data = data()
      ref = deliver(pipeline, body(data))

      assert_receive {:fake_reject, ^ref, 7, opts}
      assert opts[:requeue] == true
      refute_received {:fake_ack, ^ref, _}

      rows = stored(data["purchase_id"])
      assert length(rows.orders) == 2
      assert length(rows.processed) == 1

      assert latest_statuses(data["purchase_id"]) == [
               {"shop_42", :accepted},
               {"shop_7", :accepted}
             ]
    end

    test "no confirm within 5 seconds returns the message to the queue with a requeue",
         %{pipeline: pipeline, control: control} do
      FakeBroker.set(control, :confirm, :timeout)
      ref = deliver(pipeline, body())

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
      ref = deliver(pipeline, body())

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

      ref = deliver(pipeline, body())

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
          ref = deliver(pipeline, body())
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
