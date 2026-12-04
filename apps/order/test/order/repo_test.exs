defmodule Order.RepoTest do
  use ExUnit.Case, async: true

  # This test needs order-db, and fails when it is not reachable. From the
  # repository root, start it with `docker compose up -d --wait order-db`.
  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Order.Repo)
  end

  test "a query through Order.Repo reaches the order database" do
    assert {:ok, %{rows: [["order"]]}} =
             Ecto.Adapters.SQL.query(Order.Repo, "SELECT current_database()", [])
  end
end
