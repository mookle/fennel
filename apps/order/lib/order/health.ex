defmodule Order.Health do
  @moduledoc """
  Whether `order` can serve, which is whether its database answers.

  The probe runs `SELECT 1` through `Order.Repo` and gives up after
  `timeout/0`, so `/healthz` answers inside the Compose healthcheck's
  5-second timeout even while the database hangs. The repo reconnects on its
  own, so the probe passes again once the database is back, without a restart.
  """

  # Well inside the Compose healthcheck's timeout of 5 seconds.
  @timeout 2_000

  @doc "How long the probe waits for the database, in milliseconds."
  def timeout, do: @timeout

  @doc """
  Returns `:ok` when `probe` returns `{:ok, _}` within `timeout`
  milliseconds, and `:unavailable` when it returns anything else, raises,
  exits or takes longer. The default probe is `SELECT 1` through
  `Order.Repo`.
  """
  @spec check((-> term()), non_neg_integer()) :: :ok | :unavailable
  def check(probe \\ &select_one/0, timeout \\ @timeout) do
    # The probe runs in a task so that a hung connection cannot hold the
    # request past the timeout. async_nolink keeps a crash in the probe from
    # taking the request process with it.
    task = Task.Supervisor.async_nolink(Order.Health.TaskSupervisor, probe)

    case Task.yield(task, timeout) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, _}} -> :ok
      _ -> :unavailable
    end
  end

  # The healthcheck probes every few seconds, so the query stays out of the
  # log.
  defp select_one,
    do: Ecto.Adapters.SQL.query(Order.Repo, "SELECT 1", [], timeout: @timeout, log: false)
end
