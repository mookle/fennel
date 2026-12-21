defmodule Order.Application do
  @moduledoc false

  use Application

  require Logger

  @impl true
  def start(_type, _args) do
    install_log_filter()

    # The migrations finish before the supervisor starts the HTTP server, so
    # no request reaches a database that lacks a table.
    with :ok <- migrate() do
      opts = [strategy: :one_for_one, name: Order.Supervisor]
      Supervisor.start_link(children(), opts)
    end
  end

  defp migrate do
    if Application.fetch_env!(:order, :migrate) do
      case Order.Release.migrate() do
        :ok ->
          :ok

        {:error, message} = error ->
          Logger.error(message)
          error
      end
    else
      :ok
    end
  end

  # The broadway_rabbitmq producer logs every failed connection attempt;
  # Order.Consumer.Client logs once per run of failures in its place.
  defp install_log_filter do
    case :logger.add_primary_filter(
           :order_consumer_connect_attempts,
           {&Order.Consumer.Client.log_filter/2, nil}
         ) do
      :ok -> :ok
      {:error, {:already_exist, _}} -> :ok
    end
  end

  defp children do
    # Order.Health runs each probe of the database under the task supervisor.
    base = [Order.Repo, {Task.Supervisor, name: Order.Health.TaskSupervisor}]

    if Application.fetch_env!(:order, :server) do
      # The publisher starts before the consumer, which publishes through it.
      # Both connect in the background, so the listener does not wait for
      # the broker. The lifeline comes last, so on shutdown the supervisor
      # stops it first, and a consumer that waits for the database stops
      # waiting before the supervisor stops anything else.
      base ++
        [
          Order.Publisher,
          Order.Consumer,
          {Bandit, plug: Order.Router, port: Application.fetch_env!(:order, :port)},
          Order.Consumer.Lifeline
        ]
    else
      base
    end
  end
end
