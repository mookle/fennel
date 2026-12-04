ExUnit.start()

# Each test that reaches the database checks out its own connection, inside a
# transaction the sandbox rolls back.
Ecto.Adapters.SQL.Sandbox.mode(Order.Repo, :manual)
