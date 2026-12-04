defmodule Order.RuntimeConfigTest do
  # The tests change the process environment, so they run alone.
  use ExUnit.Case, async: false

  @runtime Path.expand("../../config/runtime.exs", __DIR__)
  @vars ["FENNEL_ORDER_DSN", "FENNEL_ORDER_PORT"]
  @dsn "postgres://order:order@order-db:5432/order"

  setup do
    saved = Map.new(@vars, &{&1, System.get_env(&1)})

    on_exit(fn ->
      Enum.each(saved, fn
        {name, nil} -> System.delete_env(name)
        {name, value} -> System.put_env(name, value)
      end)
    end)
  end

  defp read(env, vars) do
    Enum.each(@vars, &System.delete_env/1)
    Enum.each(vars, fn {name, value} -> System.put_env(name, value) end)
    Config.Reader.read!(@runtime, env: env)
  end

  test "the release reads the database URL" do
    config = read(:prod, %{"FENNEL_ORDER_DSN" => @dsn})

    assert config[:order][Order.Repo][:url] == @dsn
  end

  test "the port defaults to 4001" do
    assert read(:prod, %{"FENNEL_ORDER_DSN" => @dsn})[:order][:port] == 4001
  end

  test "FENNEL_ORDER_PORT sets the port" do
    vars = %{"FENNEL_ORDER_DSN" => @dsn, "FENNEL_ORDER_PORT" => "4101"}

    assert read(:prod, vars)[:order][:port] == 4101
  end

  test "the test run needs no database URL" do
    config = read(:test, %{})

    refute Keyword.has_key?(config[:order], Order.Repo)
  end

  test "the release refuses to start with FENNEL_ORDER_DSN unset" do
    assert_raise RuntimeError, ~r/FENNEL_ORDER_DSN/, fn -> read(:prod, %{}) end
  end

  for blank <- ["", " ", "   ", "\t\n"] do
    test "the release refuses to start with FENNEL_ORDER_DSN of #{inspect(blank)}" do
      assert_raise RuntimeError, ~r/FENNEL_ORDER_DSN/, fn ->
        read(:prod, %{"FENNEL_ORDER_DSN" => unquote(blank)})
      end
    end
  end
end
