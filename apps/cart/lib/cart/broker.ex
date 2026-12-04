defmodule Cart.Broker do
  @moduledoc """
  The connection from `cart` to RabbitMQ, and the one place in `cart` that
  publishes to it.

  The process connects in the background, so `cart` starts and serves while
  the broker is down. It holds one connection and one channel in confirm mode.
  When either goes, it logs the loss once at warning level and connects again
  after the reconnect interval, and it keeps trying until a connection opens.
  It logs the first failed attempt in a run of failures, and not the ones
  that follow, so a broker that stays down does not flood the log.

  `publish/5` waits for the broker's confirm. While there is no connection it
  fails at once, and it never waits for a reconnect. Publishes go one at a
  time. It drops without publishing a request that reaches its turn with half
  a second or less of its caller's wait left. Otherwise it publishes, and the
  confirm can still come after the caller gave up, so the caller gets an
  error for a message the broker took. It logs each failed publish once,
  whether or not the caller still waits.

  It reads the broker URL from the `:amqp_url` application config, which
  holds the password. The URL stays out of the start arguments, and
  `format_status/1` hides it, so a crash report does not print it. Every log
  line replaces the password with `[redacted]`.

  ## Options

    * `:name` - the registered name, `Cart.Broker` by default.
    * `:url` - the broker URL, in place of the `:amqp_url` config. The tests
      set it.
    * `:client` - a `{module, arg}` pair, where the module implements
      `Cart.Broker.Client`. `{Cart.Broker.AMQPClient, nil}` by default.
    * `:reconnect_interval` - the wait in milliseconds before the next
      connection attempt, 2,000 by default.

  The wait for the broker's confirm is at most 5 seconds, and less when the
  request waited for its turn: the caller's time left, less half a second to
  answer.
  """

  use GenServer

  require Logger

  @default_reconnect_interval 2_000
  @confirm_timeout 5_000

  # How much longer than the confirm timeout a caller waits for the process to
  # answer, to allow for the publish itself.
  @call_margin 1_000

  # The time the process keeps back from a caller's deadline to publish and
  # answer, so its answer reaches the caller before the caller gives up.
  @reply_margin 500

  @doc false
  def child_spec(opts) do
    %{id: __MODULE__, start: {__MODULE__, :start_link, [opts]}}
  end

  @doc "Starts the process. See the moduledoc for the options."
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, opts, name: Keyword.get(opts, :name, __MODULE__))
  end

  @doc """
  Publishes `payload` to `exchange` with `routing_key` and the message
  `properties`, and waits up to 5 seconds for the broker's confirm.

  Publishes go one at a time, so a call can wait for its turn. The caller
  waits 6 seconds in all, for its turn and the confirm together. The process
  takes the time left, less half a second to answer, as the bound on the
  confirm, and it drops a request whose time ran out while it waited, so it
  never publishes a message after its caller gave up waiting for its turn.

  Returns `:ok` once the broker acks the message. Returns `{:error, reason}`
  when there is no connection (`:not_connected`), when the broker nacks the
  message (`:nack`), when no confirm comes in time or the request waited too
  long for its turn (`:timeout`), or when the publish itself fails. The
  process logs each failure once, at warning level, and the caller logs only
  when the process is not running.

  `opts` takes `:timeout`, the caller's whole wait in milliseconds, 6,000 by
  default. The tests set it.
  """
  @spec publish(GenServer.server(), String.t(), String.t(), binary(), keyword()) ::
          :ok | {:error, term()}
  def publish(server \\ __MODULE__, exchange, routing_key, payload, properties),
    do: publish(server, exchange, routing_key, payload, properties, [])

  @doc false
  @spec publish(GenServer.server(), String.t(), String.t(), binary(), keyword(), keyword()) ::
          :ok | {:error, term()}
  def publish(server, exchange, routing_key, payload, properties, opts) do
    timeout = Keyword.get(opts, :timeout, @confirm_timeout + @call_margin)
    # Taken before the call starts, so the caller gives up no earlier than
    # the deadline the process works to.
    deadline = now() + timeout
    message = {:publish, exchange, routing_key, payload, properties, deadline}
    GenServer.call(server, message, timeout)
  catch
    # The process answers every request it takes, and logs the failure
    # itself, even after the caller gave up; a timeout here means it was busy
    # past the deadline.
    :exit, {:timeout, _} ->
      {:error, :timeout}

    :exit, reason ->
      Logger.warning("publish of #{routing_key} failed: Cart.Broker is not running or exited")
      {:error, {:not_running, reason}}
  end

  @doc "Whether the process holds an open connection and channel."
  @spec connected?(GenServer.server()) :: boolean()
  def connected?(server \\ __MODULE__), do: GenServer.call(server, :connected?)

  @impl true
  def init(opts) do
    # So terminate/2 runs on shutdown and closes the connection.
    Process.flag(:trap_exit, true)
    url = Keyword.get_lazy(opts, :url, fn -> Application.get_env(:cart, :amqp_url) end)

    state = %{
      url: url,
      password: password(url),
      client: Keyword.get(opts, :client, {Cart.Broker.AMQPClient, nil}),
      reconnect_interval: Keyword.get(opts, :reconnect_interval, @default_reconnect_interval),
      handle: nil,
      monitors: [],
      connecting: nil,
      failing: false
    }

    if url == nil do
      Logger.warning("no broker URL is configured, so cart never connects and checkout fails")
      {:ok, state}
    else
      {:ok, state, {:continue, :connect}}
    end
  end

  @impl true
  def handle_continue(:connect, state), do: {:noreply, start_connect(state)}

  @impl true
  def handle_call(:connected?, _from, state), do: {:reply, state.handle != nil, state}

  def handle_call(
        {:publish, _exchange, routing_key, _payload, _properties, deadline},
        _from,
        %{handle: nil} = state
      ) do
    log_failed_publish(state, routing_key, :not_connected, deadline)
    {:reply, {:error, :not_connected}, state}
  end

  def handle_call({:publish, exchange, routing_key, payload, properties, deadline}, _from, state) do
    if confirm_wait(deadline) <= 0 do
      # The request waited so long for its turn that half a second or less of
      # its caller's wait is left, so it is never published.
      log_failed_publish(
        state,
        routing_key,
        "waited too long for its turn, not published",
        deadline
      )

      {:reply, {:error, :timeout}, state}
    else
      result = publish_and_confirm(state, exchange, routing_key, payload, properties, deadline)

      case result do
        :ok ->
          if now() >= deadline do
            Logger.warning(
              "publish of #{routing_key} was confirmed after the caller gave up waiting, " <>
                "so its checkout failed"
            )
          end

        {:error, reason} ->
          log_failed_publish(state, routing_key, reason, deadline)
      end

      {:reply, result, state}
    end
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
        Logger.info("connected to the broker")
        {:noreply, %{state | handle: handle, monitors: monitors, failing: false}}

      {:error, reason} ->
        {:noreply, connect_failed(state, reason)}
    end
  end

  # The connection attempt died before it could report.
  def handle_info({:DOWN, ref, :process, _pid, reason}, %{connecting: {_, ref}} = state) do
    {:noreply, connect_failed(%{state | connecting: nil}, {:exit, reason})}
  end

  def handle_info({:DOWN, ref, :process, _pid, reason}, state) do
    if ref in state.monitors do
      Logger.warning("lost the connection to the broker: #{redact(state, reason)}")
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
      Logger.warning("cannot connect to the broker: #{redact(state, reason)}")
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

  defp publish_and_confirm(state, exchange, routing_key, payload, properties, deadline) do
    {module, _arg} = state.client

    try do
      with :ok <- module.publish(state.handle, exchange, routing_key, payload, properties) do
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

  # How long the process may wait for a confirm and still answer before the
  # caller's deadline: the time left less the reply margin, at most the
  # confirm timeout.
  defp confirm_wait(deadline), do: min(@confirm_timeout, deadline - @reply_margin - now())

  defp now, do: System.monotonic_time(:millisecond)

  # The caller gets a 502 for every failure here, and the caller does not log
  # a timeout, so this is the one line for it. A failure the process finds
  # after the caller gave up says so.
  defp log_failed_publish(state, routing_key, reason, deadline) do
    suffix = if now() >= deadline, do: ", after the caller gave up waiting", else: ""
    Logger.warning("publish of #{routing_key} failed: #{redact(state, reason)}#{suffix}")
  end

  # The password from the URL's userinfo, decoded, or nil when it has none.
  defp password(nil), do: nil

  defp password(url) do
    with %URI{userinfo: userinfo} when is_binary(userinfo) <- URI.parse(url),
         [_user, password] <- String.split(userinfo, ":", parts: 2),
         true <- password != "" do
      URI.decode(password)
    else
      _ -> nil
    end
  rescue
    _ -> nil
  end

  # Renders `reason` for a log line, with the password replaced, in both its
  # decoded and its URL-encoded form.
  defp redact(state, reason) do
    text = if is_binary(reason), do: reason, else: inspect(reason)

    case state.password do
      nil ->
        text

      password ->
        text
        |> String.replace(password, "[redacted]")
        |> String.replace(URI.encode_www_form(password), "[redacted]")
        |> String.replace(URI.encode(password, &URI.char_unreserved?/1), "[redacted]")
    end
  end
end
