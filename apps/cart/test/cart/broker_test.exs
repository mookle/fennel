defmodule Cart.BrokerTest do
  # The tests read the log, which is global, so they run alone.
  use ExUnit.Case, async: false

  # The tests that read the log capture it themselves. This keeps the rest of
  # it out of the test output.
  @moduletag :capture_log

  import ExUnit.CaptureLog

  alias Cart.FakeBroker

  @password "s3cret/pw"
  @url "amqp://cart:s3cret%2Fpw@rabbitmq.test:5672"
  @props [persistent: true, content_type: "application/json"]

  setup do
    {:ok, control: FakeBroker.start()}
  end

  # Starts a broker process on the fake, with a short reconnect interval.
  defp start_broker(control, opts \\ []) do
    opts =
      Keyword.merge(
        [
          name: :"broker_#{System.unique_integer([:positive])}",
          url: @url,
          client: {FakeBroker, control},
          reconnect_interval: 20
        ],
        opts
      )

    start_supervised!({Cart.Broker, opts})
    opts[:name]
  end

  defp wait_until(fun, tries \\ 100) do
    cond do
      fun.() -> :ok
      tries == 0 -> flunk("the condition did not hold within a second")
      true -> Process.sleep(10) && wait_until(fun, tries - 1)
    end
  end

  defp start_connected(control) do
    broker = start_broker(control)
    wait_until(fn -> Cart.Broker.connected?(broker) end)
    assert_received {:fake_connected, conn}
    {broker, conn}
  end

  # The lines Cart.Broker logs at warning level or above.
  defp warnings(log) do
    log
    |> String.split("\n")
    |> Enum.filter(&(&1 =~ ~r/\[(warning|error|critical|alert|emergency)\]/))
  end

  test "connects to the configured URL", %{control: control} do
    start_connected(control)

    assert_received {:fake_connect, @url}
  end

  test "publishes the payload to the exchange with the routing key and properties", %{
    control: control
  } do
    {broker, _conn} = start_connected(control)

    assert Cart.Broker.publish(broker, "fennel.events", "purchase.submitted", "{}", @props) == :ok
    assert_received {:fake_publish, "fennel.events", "purchase.submitted", "{}", @props}
  end

  test "waits for the confirm with a 5-second bound, after the publish", %{control: control} do
    {broker, _conn} = start_connected(control)

    Cart.Broker.publish(broker, "fennel.events", "purchase.submitted", "{}", @props)

    assert {:messages, messages} = Process.info(self(), :messages)
    kinds = for m <- messages, elem(m, 0) in [:fake_publish, :fake_wait], do: elem(m, 0)
    assert kinds == [:fake_publish, :fake_wait]
    assert_received {:fake_wait, 5_000}
  end

  for {answer, reason} <- [{false, :nack}, {:timeout, :timeout}] do
    test "returns {:error, #{inspect(reason)}} and logs it once when the confirm is #{inspect(answer)}",
         %{control: control} do
      {broker, _conn} = start_connected(control)
      FakeBroker.set(control, :confirm, unquote(answer))

      log =
        capture_log(fn ->
          assert Cart.Broker.publish(broker, "fennel.events", "purchase.submitted", "{}", @props) ==
                   {:error, unquote(reason)}
        end)

      assert [line] = warnings(log)
      assert line =~ "publish of purchase.submitted failed"
      assert line =~ inspect(unquote(reason))
    end
  end

  test "returns the error when the publish itself fails", %{control: control} do
    {broker, _conn} = start_connected(control)
    FakeBroker.set(control, :publish, {:error, :blocked})

    log =
      capture_log(fn ->
        assert Cart.Broker.publish(broker, "fennel.events", "purchase.submitted", "{}", @props) ==
                 {:error, :blocked}
      end)

    refute_received {:fake_wait, _}
    assert [line] = warnings(log)
    assert line =~ ":blocked"
  end

  # Starts a publish in a task, and waits until the fake has seen it, so the
  # next publish queues behind it.
  defp publish_in_background(broker, payload) do
    task =
      Task.async(fn ->
        Cart.Broker.publish(broker, "fennel.events", "purchase.submitted", payload, @props)
      end)

    assert_receive {:fake_publish, _, _, ^payload, _}
    task
  end

  test "drops, and logs once, a publish whose caller would give up while it waits its turn", %{
    control: control
  } do
    {broker, _conn} = start_connected(control)
    FakeBroker.set(control, :confirm_delay, 1_400)

    log =
      capture_log(fn ->
        first = publish_in_background(broker, "first")

        # The process reaches this one 1.4 seconds in, past the time it needs
        # to publish and answer within the caller's 1.5 seconds.
        assert Cart.Broker.publish(
                 broker,
                 "fennel.events",
                 "purchase.submitted",
                 "second",
                 @props,
                 timeout: 1_500
               ) == {:error, :timeout}

        assert Task.await(first) == :ok
        # Lets the process finish with the second request before the log is read.
        Cart.Broker.connected?(broker)
      end)

    refute_received {:fake_publish, _, _, "second", _}
    assert [line] = warnings(log)
    assert line =~ "publish of purchase.submitted failed: waited too long for its turn"
  end

  test "bounds the confirm by the time its caller has left after waiting its turn", %{
    control: control
  } do
    {broker, _conn} = start_connected(control)
    FakeBroker.set(control, :confirm_delay, 300)

    first = publish_in_background(broker, "first")

    assert Cart.Broker.publish(
             broker,
             "fennel.events",
             "purchase.submitted",
             "second",
             @props,
             timeout: 1_500
           ) == :ok

    assert Task.await(first) == :ok
    assert_received {:fake_publish, _, _, "second", _}
    assert_received {:fake_wait, 5_000}
    assert_received {:fake_wait, wait}
    # At most 1.5 seconds, less the 0.3 the second waited and the half second
    # the process keeps back to answer.
    assert wait > 0 and wait <= 700
  end

  test "logs a failure it finds after the caller gave up once, and the caller logs none", %{
    control: control
  } do
    {broker, _conn} = start_connected(control)
    FakeBroker.set(control, :confirm, false)
    # The publish blocks past the caller's deadline.
    FakeBroker.set(control, :publish_delay, 800)

    log =
      capture_log(fn ->
        assert Cart.Broker.publish(
                 broker,
                 "fennel.events",
                 "purchase.submitted",
                 "{}",
                 @props,
                 timeout: 700
               ) == {:error, :timeout}

        # Lets the process finish before the log is read.
        Cart.Broker.connected?(broker)
      end)

    assert [line] = warnings(log)
    assert line =~ "publish of purchase.submitted failed: :nack, after the caller gave up waiting"
  end

  test "logs a confirm that comes after the caller gave up, once", %{control: control} do
    {broker, _conn} = start_connected(control)
    FakeBroker.set(control, :publish_delay, 800)

    log =
      capture_log(fn ->
        assert Cart.Broker.publish(
                 broker,
                 "fennel.events",
                 "purchase.submitted",
                 "{}",
                 @props,
                 timeout: 700
               ) == {:error, :timeout}

        Cart.Broker.connected?(broker)
      end)

    assert [line] = warnings(log)
    assert line =~ "was confirmed after the caller gave up waiting"
  end

  test "returns {:error, :not_connected} at once while no connection is open", %{control: control} do
    FakeBroker.set(control, :connect, {:error, :econnrefused})

    log =
      capture_log(fn ->
        broker = start_broker(control, reconnect_interval: 60_000)
        assert_receive {:fake_connect, _}

        {micros, result} =
          :timer.tc(fn ->
            Cart.Broker.publish(broker, "fennel.events", "purchase.submitted", "{}", @props)
          end)

        assert result == {:error, :not_connected}
        assert micros < 500_000
      end)

    refute_received {:fake_publish, _, _, _, _}

    assert Enum.any?(
             warnings(log),
             &(&1 =~ "publish of purchase.submitted failed: :not_connected")
           )
  end

  # A client whose connect never returns, which stands for a broker that does
  # not answer.
  defmodule Hanging do
    @behaviour Cart.Broker.Client
    @impl true
    def connect(_url, test) do
      send(test, :hanging)
      Process.sleep(:infinity)
    end

    @impl true
    def watch(_handle), do: []
    @impl true
    def publish(_handle, _exchange, _routing_key, _payload, _properties), do: :ok
    @impl true
    def wait_for_confirms(_handle, _timeout), do: true
    @impl true
    def close(_handle), do: :ok
  end

  test "returns {:error, :not_connected} at once while a connection attempt is in flight" do
    capture_log(fn ->
      broker = start_broker(nil, client: {Hanging, self()})
      assert_receive :hanging

      {micros, result} =
        :timer.tc(fn ->
          Cart.Broker.publish(broker, "fennel.events", "purchase.submitted", "{}", @props)
        end)

      assert result == {:error, :not_connected}
      assert micros < 500_000
    end)
  end

  test "starts while the broker is down, and connects once it is up", %{control: control} do
    FakeBroker.set(control, :connect, {:error, :econnrefused})

    capture_log(fn ->
      broker = start_broker(control)
      assert_receive {:fake_connect, _}
      refute Cart.Broker.connected?(broker)

      FakeBroker.set(control, :connect, :ok)
      wait_until(fn -> Cart.Broker.connected?(broker) end)

      assert Cart.Broker.publish(broker, "fennel.events", "purchase.submitted", "{}", @props) ==
               :ok
    end)
  end

  test "logs the first failed connection attempt in a run, once, with the reason", %{
    control: control
  } do
    FakeBroker.set(control, :connect, {:error, :econnrefused})

    log =
      capture_log(fn ->
        start_broker(control)
        # Several attempts, 20 ms apart.
        for _ <- 1..3, do: assert_receive({:fake_connect, _})
      end)

    assert [line] = warnings(log)
    assert line =~ "cannot connect to the broker"
    assert line =~ "econnrefused"
  end

  test "after the connection drops, logs the loss once, reconnects and publishes again", %{
    control: control
  } do
    {broker, conn} = start_connected(control)

    log =
      capture_log(fn ->
        Process.exit(conn, :connection_forced)
        assert_receive {:fake_connected, new_conn}
        assert new_conn != conn
        wait_until(fn -> Cart.Broker.connected?(broker) end)
      end)

    assert [line] = warnings(log)
    assert line =~ "lost the connection to the broker"
    assert line =~ "connection_forced"

    assert Cart.Broker.publish(broker, "fennel.events", "purchase.submitted", "{}", @props) == :ok
  end

  test "keeps the password out of every log line", %{control: control} do
    # A reason that carries the password, in both its forms.
    FakeBroker.set(control, :connect, {:error, {:auth_failure, @url, @password}})

    log =
      capture_log(fn ->
        broker = start_broker(control)
        assert_receive {:fake_connect, _}
        Cart.Broker.publish(broker, "fennel.events", "purchase.submitted", "{}", @props)
      end)

    assert log =~ "cannot connect to the broker"
    assert log =~ "[redacted]"
    refute log =~ @password
    refute log =~ "s3cret%2Fpw"
  end

  test "keeps the URL out of the process status", %{control: control} do
    {broker, _conn} = start_connected(control)

    status = broker |> :sys.get_status() |> inspect(limit: :infinity)

    refute status =~ "s3cret"
  end

  test "returns an error when the process is not running" do
    log =
      capture_log(fn ->
        assert {:error, {:not_running, _}} =
                 Cart.Broker.publish(
                   :no_such_broker,
                   "fennel.events",
                   "purchase.submitted",
                   "{}",
                   @props
                 )
      end)

    assert [line] = warnings(log)
    assert line =~ "publish of purchase.submitted failed"
  end
end
