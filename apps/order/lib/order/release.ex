defmodule Order.Release do
  @moduledoc """
  Runs the migrations of `Order.Repo` when the service starts, before the HTTP
  server takes a request. A migration file under
  `priv/repo/migrations` is all a new table needs.
  """

  @repo Order.Repo

  @doc """
  Checks that the database answers, then runs every pending migration.

  Returns `{:error, message}` when the database does not answer, so the
  release exits rather than serve without it.
  """
  @spec migrate() :: :ok | {:error, String.t()}
  def migrate do
    case Ecto.Migrator.with_repo(@repo, &check_and_run/1) do
      {:ok, result, _started} -> result
      {:error, reason} -> {:error, "order could not start its repo: #{inspect(reason)}"}
    end
  end

  defp check_and_run(repo) do
    case Ecto.Adapters.SQL.query(repo, "SELECT 1", []) do
      {:ok, _result} ->
        Ecto.Migrator.run(repo, :up, all: true)
        :ok

      {:error, _error} ->
        config = repo.config()

        # The message names the host and port, and never the URL, which
        # holds the password. The pool's own error advises on pool sizes,
        # which misleads here, so the message leaves it out; Postgrex logs
        # the cause of each failed connection.
        {:error,
         "order cannot reach the database at #{config[:hostname]}:#{config[:port] || 5432}; " <>
           "the release cannot start without it"}
    end
  end
end
