defmodule Cart.FakeBroker do
  @moduledoc """
  A `Cart.Broker.Client` that stands in for RabbitMQ, because `mix test`
  cannot reach the broker.

  `start/0` starts a control process for the calling test. Pass
  `{Cart.FakeBroker, control}` as the `:client` option of `Cart.Broker`. The
  fake reports each call to the test process as a message, and answers as
  `set/3` last told it:

    * `:connect` - `:ok` (the default) or `{:error, reason}`.
    * `:publish` - `:ok` (the default) or `{:error, reason}`.
    * `:confirm` - `true` (the default), `false` for a nack, or `:timeout`.
    * `:publish_delay` and `:confirm_delay` - how many milliseconds the
      publish and the wait for the confirm take before they answer, 0 by
      default.

  The messages are `{:fake_connect, url}`, `{:fake_connected, conn}`,
  `{:fake_publish, exchange, routing_key, payload, properties}`,
  `{:fake_wait, timeout}` and `{:fake_close, conn}`. `conn` is a process that
  stands for the connection. Kill it to drop the connection.
  """

  @behaviour Cart.Broker.Client

  @doc "Starts a control process that reports to the calling process."
  def start do
    test = self()

    {:ok, control} =
      Agent.start(fn ->
        %{
          test: test,
          connect: :ok,
          publish: :ok,
          confirm: true,
          publish_delay: 0,
          confirm_delay: 0
        }
      end)

    ExUnit.Callbacks.on_exit(fn -> if Process.alive?(control), do: Agent.stop(control) end)
    control
  end

  @doc "Sets how the fake answers `key` from now on."
  def set(control, key, value)
      when key in [:connect, :publish, :confirm, :publish_delay, :confirm_delay] do
    Agent.update(control, &Map.put(&1, key, value))
  end

  defp get(control), do: Agent.get(control, & &1)

  @impl true
  def connect(url, control) do
    %{test: test, connect: answer} = get(control)
    send(test, {:fake_connect, url})

    case answer do
      :ok ->
        conn = spawn_connection()
        send(test, {:fake_connected, conn})
        {:ok, %{control: control, conn: conn}}

      {:error, _reason} = error ->
        error
    end
  end

  # The connection lives until close/1 stops it or the test kills it.
  # Cart.Broker closes it when it stops, so it outlives no test.
  defp spawn_connection do
    spawn(fn ->
      receive do
        :stop -> :ok
      end
    end)
  end

  @impl true
  def watch(%{conn: conn}), do: [conn]

  @impl true
  def publish(%{control: control}, exchange, routing_key, payload, properties) do
    %{test: test, publish: answer, publish_delay: delay} = get(control)
    send(test, {:fake_publish, exchange, routing_key, payload, properties})
    Process.sleep(delay)
    answer
  end

  @impl true
  def wait_for_confirms(%{control: control}, timeout) do
    %{test: test, confirm: answer, confirm_delay: delay} = get(control)
    send(test, {:fake_wait, timeout})
    Process.sleep(delay)
    answer
  end

  @impl true
  def close(%{control: control, conn: conn}) do
    if Process.alive?(control), do: send(get(control).test, {:fake_close, conn})
    send(conn, :stop)
    :ok
  end
end
