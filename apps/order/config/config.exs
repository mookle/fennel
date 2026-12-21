import Config

config :order, ecto_repos: [Order.Repo]

# The supervisor kills each connection of the pool at once when order shuts
# down. A connection that tries to reach a database that is down traps
# exits, and holds its shutdown until the attempt ends, which takes seconds
# when the database's host name no longer resolves. The pool stops its
# connections one at a time, so a grace period for each would add up to more
# than Docker's stop timeout once a wait for the database ends on SIGTERM.
# Nothing uses the pool by then: every child that does stops before the
# repo.
config :order, Order.Repo, shutdown: :brutal_kill

# Postgrex encodes and decodes jsonb, the delivery address of an Order, with
# Elixir's own JSON module rather than a library the release would gain.
# Postgrex reads this when it compiles.
config :postgrex, :json_library, JSON

# The tests call the router directly, so the test run starts no listener and
# never contends for the port with a running container. The application does
# not migrate at start in the test run; test/test_helper.exs runs the
# migrations before the tests instead.
config :order,
  server: config_env() != :test,
  migrate: config_env() != :test

# The tests reach the order-db that Compose publishes on loopback, at the URL
# in FENNEL_ORDER_TEST_DSN. Unset, the URL names the default host port of
# order-db. A tree whose host ports Docker picks sets the variable from
# `docker compose port order-db 5432`. The sandbox wraps each test in a
# transaction it rolls back, so a test leaves no rows behind. The release
# sets the URL in runtime.exs.
if config_env() == :test do
  config :order, Order.Repo,
    url: System.get_env("FENNEL_ORDER_TEST_DSN", "postgres://order:order@127.0.0.1:54322/order"),
    pool: Ecto.Adapters.SQL.Sandbox
end
