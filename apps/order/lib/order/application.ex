defmodule Order.Application do
  @moduledoc false

  use Application

  require Logger

  @impl true
  def start(_type, _args) do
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

  defp children do
    # Order.Health runs each probe of the database under the task supervisor.
    base = [Order.Repo, {Task.Supervisor, name: Order.Health.TaskSupervisor}]

    if Application.fetch_env!(:order, :server) do
      base ++ [{Bandit, plug: Order.Router, port: Application.fetch_env!(:order, :port)}]
    else
      base
    end
  end
end
