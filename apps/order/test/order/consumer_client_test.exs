defmodule Order.Consumer.ClientTest do
  # The tests read the log, which every test writes to.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Order.Consumer.Client
  alias Order.FakeConsumerClient

  @moduletag :capture_log

  @password "test-consumer-password-91d3"
  @url "amqp://order:#{@password}@rabbitmq.test:5672"

  setup do
    control = self()
    on_exit(fn -> :persistent_term.erase({FakeConsumerClient, control}) end)
    :ok
  end

  defp init!(url \\ @url) do
    {:ok, config} =
      Client.init(
        connection: [],
        url: fn -> url end,
        inner: FakeConsumerClient,
        control: self()
      )

    config
  end

  defp lines(log, text), do: log |> String.split("\n") |> Enum.filter(&(&1 =~ text))

  test "the config holds no URL, and the call that connects gets it" do
    config = init!()
    refute inspect(config) =~ @password

    Client.setup_channel(config)

    assert_received {:fake_setup_channel, @url}
  end

  test "logs the first failed attempt in a run once, at warning level, without the password" do
    FakeConsumerClient.set_answer(self(), {:error, {:auth_failure, ~c"bad #{@password}"}})

    log =
      capture_log(fn ->
        for _ <- 1..3, do: Client.setup_channel(init!())

        FakeConsumerClient.set_answer(self(), {:ok, :channel})
        assert {:ok, :channel} = Client.setup_channel(init!())

        FakeConsumerClient.set_answer(self(), {:error, :econnrefused})
        for _ <- 1..3, do: Client.setup_channel(init!())
      end)

    assert [first, second] = lines(log, "consumer cannot connect to the broker")
    assert first =~ "[warning]"
    assert first =~ "auth_failure"
    assert second =~ "econnrefused"
    assert [connected] = lines(log, "consumer connected to the broker")
    assert connected =~ "[info]"
    refute log =~ @password
  end

  test "hands the producer a reason it backs off on, whatever the failure" do
    for reason <- [:timeout, :ehostunreach, {:auth_failure, ~c"Disconnected"}, :econnrefused] do
      FakeConsumerClient.set_answer(self(), {:error, reason})

      assert {:error, :econnrefused} = Client.setup_channel(init!())
    end
  end

  test "a failure with no URL configured is logged, and connects nowhere" do
    log = capture_log(fn -> assert {:error, _} = Client.setup_channel(init!(nil)) end)

    assert [_] = lines(log, "no broker URL is configured")
    refute_received {:fake_setup_channel, _}
  end

  test "under the broadway_rabbitmq producer, a broker that stays down gives one line, and the producer keeps trying" do
    # :timeout is a reason on which the producer, left to itself, crashes.
    FakeConsumerClient.set_answer(self(), {:error, :timeout})

    log =
      capture_log(fn ->
        {:ok, producer} =
          GenStage.start(BroadwayRabbitMQ.Producer,
            queue: "order.purchase.submitted",
            connection: [],
            url: fn -> @url end,
            inner: FakeConsumerClient,
            control: self(),
            client: Client,
            on_success: :ack,
            on_failure: :reject_and_requeue,
            backoff_min: 10,
            backoff_max: 10
          )

        for _ <- 1..5, do: assert_receive({:fake_setup_channel, @url}, 1_000)
        assert Process.alive?(producer)
        GenStage.stop(producer)
      end)

    assert [line] = lines(log, "cannot connect")
    assert line =~ "consumer cannot connect to the broker"
    refute log =~ "Cannot connect to RabbitMQ broker"
    refute log =~ @password
  end
end
