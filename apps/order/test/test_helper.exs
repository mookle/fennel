# The tests need the tables, so the run migrates order-db first, outside the
# sandbox, and stops with the reason when the database does not answer. From
# the repository root, start it with `docker compose up -d --wait order-db`.
# The migration's own log lines would only clutter the output.
level = Logger.level()
Logger.configure(level: :warning)

try do
  case Order.Release.migrate() do
    :ok -> :ok
    {:error, message} -> raise message
  end
after
  Logger.configure(level: level)
end

# A message through the pipeline takes several transactions, and on a busy
# host can take longer than assert_receive's default of 100 ms. The longer
# timeout only delays a failure: refute_receive keeps its own.
ExUnit.start(assert_receive_timeout: 1_000)

# Each test that reaches the database checks out its own connection, inside a
# transaction the sandbox rolls back.
Ecto.Adapters.SQL.Sandbox.mode(Order.Repo, :manual)
