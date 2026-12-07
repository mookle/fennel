defmodule Order.PublisherTest do
  # The tests read the log, which every test writes to.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Order.FakeBroker

  @moduletag :capture_log

  @password "test-amqp-password-4b2e"
  @url "amqp://order:#{@password}@rabbitmq.test:5672"
  @messages [{"order.accepted", "one", [type: "order.accepted"]}, {"order.accepted", "two", []}]

  setup do
    {:ok, control: FakeBroker.start(), name: :"publisher_#{System.unique_integer([:positive])}"}
  end

  defp start(name, control) do
    start_supervised!(
      {Order.Publisher,
       name: name, url: @url, client: {FakeBroker, control}, reconnect_interval: 20}
    )
  end

  defp wait_until(fun, tries \\ 200) do
    cond do
      fun.() -> :ok
      tries == 0 -> flunk("the condition did not hold within 2 seconds")
      true -> Process.sleep(10) && wait_until(fun, tries - 1)
    end
  end

  defp lines(log, text), do: log |> String.split("\n") |> Enum.filter(&(&1 =~ text))

  test "connects in the background to the URL it is given", %{control: control, name: name} do
    start(name, control)

    assert_receive {:fake_connect, @url}
    wait_until(fn -> Order.Publisher.connected?(name) end)
  end

  test "publishes every message in order, then waits 5 seconds at most for their confirm", %{
    control: control,
    name: name
  } do
    start(name, control)
    wait_until(fn -> Order.Publisher.connected?(name) end)

    assert :ok = Order.Publisher.publish(name, "fennel.events", @messages)

    assert_received {:fake_publish, "fennel.events", "order.accepted", "one",
                     [type: "order.accepted"]}

    assert_received {:fake_publish, "fennel.events", "order.accepted", "two", []}
    assert_received {:fake_wait, 5_000, _}
    refute_received {:fake_wait, _, _}
  end

  test "returns :nack when the broker nacks, and :timeout when no confirm comes", %{
    control: control,
    name: name
  } do
    start(name, control)
    wait_until(fn -> Order.Publisher.connected?(name) end)

    FakeBroker.set(control, :confirm, false)
    assert {:error, :nack} = Order.Publisher.publish(name, "fennel.events", @messages)

    FakeBroker.set(control, :confirm, :timeout)
    assert {:error, :timeout} = Order.Publisher.publish(name, "fennel.events", @messages)
  end

  test "stops at the first publish that fails", %{control: control, name: name} do
    start(name, control)
    wait_until(fn -> Order.Publisher.connected?(name) end)
    FakeBroker.set(control, :publish, {:error, :blocked})

    assert {:error, :blocked} = Order.Publisher.publish(name, "fennel.events", @messages)
    assert_received {:fake_publish, _, _, "one", _}
    refute_received {:fake_publish, _, _, "two", _}
    refute_received {:fake_wait, _, _}
  end

  test "a request made while there is no connection waits for one", %{
    control: control,
    name: name
  } do
    FakeBroker.set(control, :connect, {:error, :econnrefused})
    start(name, control)
    assert_receive {:fake_connect, _}

    task = Task.async(fn -> Order.Publisher.publish(name, "fennel.events", @messages) end)
    Process.sleep(100)
    refute_received {:fake_publish, _, _, _, _}

    FakeBroker.set(control, :connect, :ok)

    assert :ok = Task.await(task)
    assert_received {:fake_publish, _, _, "one", _}
  end

  test "a request fails with :not_connected when no connection opens in time", %{
    control: control,
    name: name
  } do
    FakeBroker.set(control, :connect, {:error, :econnrefused})
    start(name, control)

    assert {:error, :not_connected} =
             Order.Publisher.publish(name, "fennel.events", @messages, timeout: 1_000)

    refute_received {:fake_publish, _, _, _, _}
  end

  test "logs the first failed attempt in a run of failures once, and the loss of a connection once",
       %{control: control, name: name} do
    FakeBroker.set(control, :connect, {:error, {:auth_failure, "bad #{@password}"}})

    log =
      capture_log(fn ->
        start(name, control)
        # Several attempts, 20 ms apart.
        for _ <- 1..4, do: assert_receive({:fake_connect, _})
        FakeBroker.set(control, :connect, :ok)
        assert_receive {:fake_connected, conn}
        wait_until(fn -> Order.Publisher.connected?(name) end)

        FakeBroker.set(control, :connect, {:error, :econnrefused})
        Process.exit(conn, :kill)
        for _ <- 1..4, do: assert_receive({:fake_connect, _})
        FakeBroker.set(control, :connect, :ok)
        wait_until(fn -> Order.Publisher.connected?(name) end)
      end)

    assert [first, second] = lines(log, "cannot connect")
    assert first =~ "[warning]"
    assert first =~ "auth_failure"
    assert second =~ "econnrefused"
    assert [lost] = lines(log, "lost the connection")
    assert lost =~ "[warning]"
    assert length(lines(log, "publisher connected to the broker")) == 2
    refute log =~ @password
  end

  test "logs each failed publish once, at warning level, with the reason", %{
    control: control,
    name: name
  } do
    start(name, control)
    wait_until(fn -> Order.Publisher.connected?(name) end)
    FakeBroker.set(control, :confirm, false)

    log = capture_log(fn -> Order.Publisher.publish(name, "fennel.events", @messages) end)

    assert [line] = lines(log, "failed")
    assert line =~ "[warning]"
    assert line =~ "nack"
  end

  test "keeps the password out of its state as a crash report prints it", %{
    control: control,
    name: name
  } do
    pid = start(name, control)

    refute inspect(:sys.get_status(pid)) =~ @password
  end
end
