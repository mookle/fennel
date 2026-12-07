defmodule Order.Publisher do
  @moduledoc """
  The connection on which `order` publishes to RabbitMQ, and the one place in
  `order` that publishes.

  The process connects in the background, so `order` starts and serves while
  the broker is down. It holds one connection and one channel in confirm mode,
  apart from the connection `Order.Consumer` consumes on. When either goes, it
  logs the loss once at warning level and connects again after the reconnect
  interval, and it keeps trying until a connection opens. It logs the first
  failed attempt in a run of failures, and not the ones that follow, so a
  broker that stays down does not flood the log.

  `publish/3` publishes a list of messages and waits for the broker's confirm
  of all of them. A request that arrives while there is no connection waits up
  to 5 seconds for one. Requests go one at a time. The process logs each
  failed request once, at warning level, with the reason.

  It reads the broker URL from the `:amqp_url` application config, which
  holds the password. The URL stays out of the start arguments, and
  `format_status/1` hides it, so a crash report does not print it. Every log
  line replaces the password with `[redacted]`.

  ## Options

    * `:name` - the registered name, `Order.Publisher` by default.
    * `:url` - the broker URL, in place of the `:amqp_url` config. The tests
      set it.
    * `:client` - a `{module, arg}` pair, where the module implements
      `Order.Publisher.Client`. `{Order.Publisher.AMQPClient, nil}` by
      default.
    * `:reconnect_interval` - the wait in milliseconds before the next
      connection attempt, 2,000 by default.
  """

  use GenServer

  require Logger

  @default_reconnect_interval 2_000

  # How long a request waits for a connection, and then for the confirm.
  @connect_wait 5_000
  @confirm_timeout 5_000

  # How much longer than both waits a caller waits for the process to answer,
  # to allow for the publish itself.
  @call_margin 1_000

  # The time the process keeps back from a caller's deadline to answer, so its
  # answer reaches the caller before the caller gives up.
  @reply_margin 500

  @type message :: {routing_key :: String.t(), payload :: binary(), properties :: keyword()}

  @doc false
  def child_spec(opts) do
    %{id: Keyword.get(opts, :name, __MODULE__), start: {__MODULE__, :start_link, [opts]}}
  end

  @doc "Starts the process. See the moduledoc for the options."
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Publishes each of `messages` to `exchange` through `server`, in order, and
  waits up to 5 seconds for the broker to confirm them all.

  While there is no connection, the request waits up to 5 seconds for one
  before it publishes. Requests go one at a time, and the caller waits 11
  seconds in all. The process drops a request whose caller would give up
  before the confirm could come, so it never publishes a message after its
  caller gave up waiting for its turn.

  Returns `:ok` once the broker acks every message. Returns `{:error, reason}`
  when no connection opens in time (`:not_connected`), when the broker nacks a
  message (`:nack`), when no confirm comes in time or the request waited too
  long for its turn (`:timeout`), or when a publish itself fails. The process
  logs each failure once, at warning level, and the caller logs only when the
  process is not running.

  `opts` takes `:timeout`, the caller's whole wait in milliseconds. The tests
  set it.
  """
  @spec publish(GenServer.server(), String.t(), [message()], keyword()) ::
          :ok | {:error, term()}
  def publish(server, exchange, messages, opts \\ []) do
    timeout = Keyword.get(opts, :timeout, @connect_wait + @confirm_timeout + @call_margin)
    # Taken before the call starts, so the caller gives up no earlier than
    # the deadline the process works to.
    deadline = now() + timeout
    GenServer.call(server, {:publish, exchange, messages, deadline}, timeout)
  catch
    # The process answers every request it takes, and logs the failure
    # itself, even after the caller gave up; a timeout here means it was busy
    # past the deadline.
    :exit, {:timeout, _} ->
      {:error, :timeout}

    :exit, reason ->
      Logger.warning(
        "publish of #{keys(messages)} failed: Order.Publisher is not running or exited"
      )

      {:error, {:not_running, reason}}
  end

  @doc "Whether the process holds an open connection and channel."
  @spec connected?(GenServer.server()) :: boolean()
  def connected?(server \\ __MODULE__), do: GenServer.call(server, :connected?)

  @impl true
  def init(opts) do
    # So terminate/2 runs on shutdown and closes the connection.
    Process.flag(:trap_exit, true)
    url = Keyword.get_lazy(opts, :url, fn -> Application.get_env(:order, :amqp_url) end)

    state = %{
      url: url,
      password: Order.Redact.password(url),
      client: Keyword.get(opts, :client, {Order.Publisher.AMQPClient, nil}),
      reconnect_interval: Keyword.get(opts, :reconnect_interval, @default_reconnect_interval),
      handle: nil,
      monitors: [],
      connecting: nil,
      failing: false,
      # The requests that wait for a connection, oldest first, each as
      # {ref, from, exchange, messages, deadline, timer}.
      waiting: []
    }

    if url == nil do
      Logger.warning("no broker URL is configured, so order never connects and publishes nothing")
      {:ok, state}
    else
      {:ok, state, {:continue, :connect}}
    end
  end

  @impl true
  def handle_continue(:connect, state), do: {:noreply, start_connect(state)}

  @impl true
  def handle_call(:connected?, _from, state), do: {:reply, state.handle != nil, state}

  def handle_call({:publish, exchange, messages, deadline}, from, %{handle: nil} = state) do
    # Wait for a connection until the connect wait runs out, or until too
    # little of the caller's wait is left to publish.
    wait = min(@connect_wait, deadline - @reply_margin - now())

    if wait <= 0 do
      log_failed(state, messages, :not_connected, deadline)
      {:reply, {:error, :not_connected}, state}
    else
      ref = make_ref()
      timer = Process.send_after(self(), {:give_up, ref}, wait)
      entry = {ref, from, exchange, messages, deadline, timer}
      {:noreply, %{state | waiting: state.waiting ++ [entry]}}
    end
  end

  def handle_call({:publish, exchange, messages, deadline}, _from, state) do
    {:reply, run(state, exchange, messages, deadline), state}
  end

  @impl true
  def handle_info(:connect, state), do: {:noreply, start_connect(state)}

  def handle_info({:connect_result, pid, result}, %{connecting: {pid, ref}} = state) do
    Process.demonitor(ref, [:flush])
    state = %{state | connecting: nil}

    case result do
      {:ok, handle} ->
        {module, _arg} = state.client
        monitors = Enum.map(module.watch(handle), &Process.monitor/1)
        Logger.info("publisher connected to the broker")
        state = %{state | handle: handle, monitors: monitors, failing: false}
        {:noreply, run_waiting(state)}

      {:error, reason} ->
        {:noreply, connect_failed(state, reason)}
    end
  end

  def handle_info({:give_up, ref}, state) do
    case List.keytake(state.waiting, ref, 0) do
      {{^ref, from, _exchange, messages, deadline, _timer}, waiting} ->
        log_failed(state, messages, :not_connected, deadline)
        GenServer.reply(from, {:error, :not_connected})
        {:noreply, %{state | waiting: waiting}}

      nil ->
        {:noreply, state}
    end
  end

  # The connection attempt died before it could report.
  def handle_info({:DOWN, ref, :process, _pid, reason}, %{connecting: {_, ref}} = state) do
    {:noreply, connect_failed(%{state | connecting: nil}, {:exit, reason})}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, state) do
    if ref in state.monitors do
      Logger.warning("publisher lost the connection to the broker: #{redact(state, reason)}")
      {:noreply, drop_connection(state) |> schedule_connect()}
    else
      {:noreply, state}
    end
  end

  def handle_info(_message, state), do: {:noreply, state}

  @impl true
  def terminate(_reason, state) do
    drop_connection(state)
    :ok
  end

  @impl true
  def format_status(status) do
    Map.update(status, :state, nil, fn
      %{url: _} = state -> %{state | url: "[redacted]", password: "[redacted]"}
      other -> other
    end)
  end

  # Runs the requests that waited for the connection, oldest first.
  defp run_waiting(state) do
    {waiting, state} = {state.waiting, %{state | waiting: []}}

    Enum.each(waiting, fn {_ref, from, exchange, messages, deadline, timer} ->
      Process.cancel_timer(timer)
      GenServer.reply(from, run(state, exchange, messages, deadline))
    end)

    state
  end

  defp run(state, exchange, messages, deadline) do
    if confirm_wait(deadline) <= 0 do
      # The request waited so long for its turn that its caller would give up
      # before the confirm could come, so it is never published.
      log_failed(state, messages, "waited too long for its turn, not published", deadline)
      {:error, :timeout}
    else
      result = publish_and_confirm(state, exchange, messages, deadline)

      case result do
        :ok ->
          if now() >= deadline do
            Logger.warning(
              "publish of #{keys(messages)} was confirmed after the caller gave up waiting"
            )
          end

        {:error, reason} ->
          log_failed(state, messages, reason, deadline)
      end

      result
    end
  end

  defp publish_and_confirm(state, exchange, messages, deadline) do
    {module, _arg} = state.client

    try do
      with :ok <- publish_each(module, state.handle, exchange, messages) do
        case module.wait_for_confirms(state.handle, max(confirm_wait(deadline), 0)) do
          true -> :ok
          false -> {:error, :nack}
          :timeout -> {:error, :timeout}
        end
      end
    catch
      # The channel or the connection went while the publish was in flight.
      :exit, reason -> {:error, {:exit, reason}}
    end
  end

  defp publish_each(module, handle, exchange, messages) do
    Enum.reduce_while(messages, :ok, fn {routing_key, payload, properties}, :ok ->
      case module.publish(handle, exchange, routing_key, payload, properties) do
        :ok -> {:cont, :ok}
        {:error, _reason} = error -> {:halt, error}
      end
    end)
  end

  defp start_connect(%{connecting: nil, handle: nil} = state) do
    parent = self()
    {module, arg} = state.client
    url = state.url

    connecting =
      spawn_monitor(fn ->
        result =
          try do
            module.connect(url, arg)
          rescue
            exception -> {:error, exception}
          catch
            kind, reason -> {:error, {kind, reason}}
          end

        send(parent, {:connect_result, self(), result})
      end)

    %{state | connecting: connecting}
  end

  defp start_connect(state), do: state

  defp connect_failed(state, reason) do
    unless state.failing do
      Logger.warning("publisher cannot connect to the broker: #{redact(state, reason)}")
    end

    schedule_connect(%{state | failing: true})
  end

  defp schedule_connect(state) do
    Process.send_after(self(), :connect, state.reconnect_interval)
    state
  end

  defp drop_connection(%{handle: nil} = state), do: state

  defp drop_connection(state) do
    {module, _arg} = state.client
    Enum.each(state.monitors, &Process.demonitor(&1, [:flush]))

    try do
      module.close(state.handle)
    catch
      _kind, _reason -> :ok
    end

    %{state | handle: nil, monitors: []}
  end

  # How long the process may wait for a confirm and still answer before the
  # caller's deadline: the time left less the reply margin, at most the
  # confirm timeout.
  defp confirm_wait(deadline), do: min(@confirm_timeout, deadline - @reply_margin - now())

  defp now, do: System.monotonic_time(:millisecond)

  defp log_failed(state, messages, reason, deadline) do
    suffix = if now() >= deadline, do: ", after the caller gave up waiting", else: ""
    Logger.warning("publish of #{keys(messages)} failed: #{redact(state, reason)}#{suffix}")
  end

  defp keys(messages) when is_list(messages) do
    messages |> Enum.map(fn {routing_key, _, _} -> routing_key end) |> Enum.join(", ")
  end

  defp keys(_messages), do: "messages"

  defp redact(state, reason), do: Order.Redact.redact(reason, state.password)
end
