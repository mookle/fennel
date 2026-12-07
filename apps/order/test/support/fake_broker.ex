defmodule Order.FakeBroker do
  @moduledoc """
  An `Order.Publisher.Client` that stands in for RabbitMQ, because `mix test`
  cannot reach the broker.

  `start/0` starts a control process for the calling test. Pass
  `{Order.FakeBroker, control}` as the `:client` option of `Order.Publisher`.
  The fake reports each call to the test process as a message, and answers as
  `set/3` last told it:

    * `:connect` - `:ok` (the default) or `{:error, reason}`.
    * `:publish` - `:ok` (the default) or `{:error, reason}`.
    * `:confirm` - `true` (the default), `false` for a nack, `:timeout`, or
      `:hold`, which holds the wait until the test sends
      `{:fake_release, answer}` to the process that waits, and then answers
      `answer`.

  The messages are `{:fake_connect, url}`, `{:fake_connected, conn}`,
  `{:fake_publish, exchange, routing_key, payload, properties}`,
  `{:fake_wait, timeout, pid}` and `{:fake_close, conn}`. `conn` is a process
  that stands for the connection. Kill it to drop the connection. `pid` is the
  process that waits for the confirm.
  """

  @behaviour Order.Publisher.Client

  @doc "Starts a control process that reports to the calling process."
  def start do
    test = self()

    {:ok, control} =
      Agent.start(fn -> %{test: test, connect: :ok, publish: :ok, confirm: true} end)

    ExUnit.Callbacks.on_exit(fn -> if Process.alive?(control), do: Agent.stop(control) end)
    control
  end

  @doc "Sets how the fake answers `key` from now on."
  def set(control, key, value) when key in [:connect, :publish, :confirm] do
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
  # Order.Publisher closes it when it stops, so it outlives no test.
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
    %{test: test, publish: answer} = get(control)
    send(test, {:fake_publish, exchange, routing_key, payload, properties})
    answer
  end

  @impl true
  def wait_for_confirms(%{control: control}, timeout) do
    %{test: test, confirm: answer} = get(control)
    send(test, {:fake_wait, timeout, self()})

    case answer do
      :hold ->
        receive do
          {:fake_release, answer} -> answer
        end

      answer ->
        answer
    end
  end

  @impl true
  def close(%{control: control, conn: conn}) do
    if Process.alive?(control), do: send(get(control).test, {:fake_close, conn})
    send(conn, :stop)
    :ok
  end
end
