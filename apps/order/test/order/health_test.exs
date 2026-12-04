defmodule Order.HealthTest do
  use ExUnit.Case, async: true

  # A probe that raises or exits logs a crash report, which these tests do
  # not read.
  @moduletag :capture_log

  test "the database answering is healthy" do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Order.Repo)

    assert Order.Health.check() == :ok
  end

  test "a probe that returns an error is unavailable" do
    error = %DBConnection.ConnectionError{message: "tcp connect: connection refused"}

    assert Order.Health.check(fn -> {:error, error} end) == :unavailable
  end

  test "a probe that raises is unavailable" do
    assert Order.Health.check(fn -> raise DBConnection.ConnectionError, "gone" end) ==
             :unavailable
  end

  test "a probe that exits is unavailable" do
    assert Order.Health.check(fn -> exit(:noproc) end) == :unavailable
  end

  test "a probe that hangs is unavailable once the timeout passes" do
    {micros, result} =
      :timer.tc(fn -> Order.Health.check(fn -> Process.sleep(:infinity) end, 100) end)

    assert result == :unavailable
    assert micros < 1_000_000
  end

  test "the default timeout answers inside the Compose healthcheck's 5 seconds" do
    assert Order.Health.timeout() < 5_000
  end
end
