defmodule Order.Consumer.Client do
  @moduledoc """
  The RabbitMQ client that the `broadway_rabbitmq` producer in
  `Order.Consumer` connects through. It wraps the producer's own client,
  `BroadwayRabbitMQ.AmqpClient`, which does the work, and changes three
  things.

    * **The URL stays out of the producer's state.** The producer keeps its
      options and its client config in its state, so a crash report would
      print a URL held there, password and all. The pipeline passes an empty
      `:connection` and a `:url` function, and this module calls the
      function and puts the URL in place only for the call that connects.
    * **One log line per run of failures.** The producer logs every failed
      attempt at error level. `log_filter/2` drops those lines, and this
      module logs the first failed attempt in a run at warning level, with the
      reason and without the password, and logs the next successful connect at
      info level.
    * **It never gives up.** The producer backs off and tries again after a
      few known reasons, such as `:econnrefused`, and crashes on any other,
      such as a timeout. This module hands the producer `:econnrefused` for
      every failure, once it has logged the real reason, so `order` keeps
      trying while the broker stays down.

  The producer itself logs the loss of an open connection, once, at warning
  level, with the reason, and that line holds no URL.

  The producer takes it through its `:client` option, which
  `broadway_rabbitmq` 0.8 accepts but does not document.

  ## Options

  Besides the options of `BroadwayRabbitMQ.AmqpClient`, which it passes on:

    * `:url` - a function of no arguments that returns the broker URL, or
      `nil` when none is configured.
    * `:inner` - the client that does the work, `BroadwayRabbitMQ.AmqpClient`
      by default. The tests set it.
  """

  @behaviour BroadwayRabbitMQ.RabbitmqClient

  require Logger

  # Whether the last attempt failed, in the process dictionary of the
  # producer, which makes every call to this module.
  @failing {__MODULE__, :failing}

  @impl true
  def init(opts) do
    {url, opts} = Keyword.pop(opts, :url, fn -> nil end)
    {inner, opts} = Keyword.pop(opts, :inner, BroadwayRabbitMQ.AmqpClient)

    with {:ok, config} <- inner.init(opts) do
      {:ok, Map.merge(config, %{url: url, inner: inner})}
    end
  end

  @impl true
  def setup_channel(config) do
    case config.url.() do
      nil ->
        failed(nil, "no broker URL is configured")

      url ->
        password = Order.Redact.password(url)

        result =
          try do
            config.inner.setup_channel(%{config | connection: url})
          rescue
            exception -> {:error, exception}
          catch
            kind, reason -> {:error, {kind, reason}}
          end

        case result do
          {:ok, channel} ->
            Process.put(@failing, false)
            Logger.info("consumer connected to the broker")
            {:ok, channel}

          {:error, reason} ->
            failed(password, reason)
        end
    end
  end

  defp failed(password, reason) do
    unless Process.get(@failing, false) do
      Logger.warning(
        "consumer cannot connect to the broker: #{Order.Redact.redact(reason, password)}"
      )
    end

    Process.put(@failing, true)
    # A reason after which the producer backs off and tries again.
    {:error, :econnrefused}
  end

  @impl true
  def ack(channel, delivery_tag), do: inner().ack(channel, delivery_tag)

  @impl true
  def reject(channel, delivery_tag, opts), do: inner().reject(channel, delivery_tag, opts)

  @impl true
  def consume(channel, config), do: config.inner.consume(channel, config)

  @impl true
  def cancel(channel, consumer_tag), do: inner().cancel(channel, consumer_tag)

  @impl true
  def close_connection(config, channel), do: config.inner.close_connection(config, channel)

  # The producer acks, rejects and cancels without the config, so these go
  # to the producer's own client. No test drives them.
  defp inner, do: BroadwayRabbitMQ.AmqpClient

  @doc """
  A `:logger` primary filter that drops the line the producer logs for each
  failed connection attempt, since `setup_channel/1` logs once per run of
  failures in its place. `Order.Application` installs it.
  """
  @spec log_filter(:logger.log_event(), term()) :: :logger.filter_return()
  def log_filter(%{meta: %{mfa: {BroadwayRabbitMQ.Producer, :handle_connection_failure, _}}}, _),
    do: :stop

  def log_filter(_event, _extra), do: :ignore
end
