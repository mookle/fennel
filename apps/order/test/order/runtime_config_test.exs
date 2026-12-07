defmodule Order.RuntimeConfigTest do
  # The tests change the process environment, so they run alone.
  use ExUnit.Case, async: false

  @runtime Path.expand("../../config/runtime.exs", __DIR__)
  @vars ["FENNEL_ORDER_DSN", "FENNEL_ORDER_PORT", "FENNEL_ORDER_AMQP_URL"]
  @dsn "postgres://order:order@order-db:5432/order"
  @amqp_url "amqp://order:order-password@rabbitmq:5672"
  @required %{"FENNEL_ORDER_DSN" => @dsn, "FENNEL_ORDER_AMQP_URL" => @amqp_url}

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
    config = read(:prod, @required)

    assert config[:order][Order.Repo][:url] == @dsn
  end

  test "the release reads the broker URL" do
    assert read(:prod, @required)[:order][:amqp_url] == @amqp_url
  end

  test "the port defaults to 4001" do
    assert read(:prod, @required)[:order][:port] == 4001
  end

  test "FENNEL_ORDER_PORT sets the port" do
    vars = Map.put(@required, "FENNEL_ORDER_PORT", "4101")

    assert read(:prod, vars)[:order][:port] == 4101
  end

  for value <- ["", " ", "\t\n", "port", "4101x", "0", "65536"] do
    test "the release refuses to start with FENNEL_ORDER_PORT of #{inspect(value)}" do
      assert_raise RuntimeError, ~r/FENNEL_ORDER_PORT/, fn ->
        read(:prod, Map.put(@required, "FENNEL_ORDER_PORT", unquote(value)))
      end
    end
  end

  test "the test run needs no database URL and no broker URL" do
    config = read(:test, %{})

    refute Keyword.has_key?(config[:order], Order.Repo)
    refute Keyword.has_key?(config[:order], :amqp_url)
  end

  for name <- ["FENNEL_ORDER_DSN", "FENNEL_ORDER_AMQP_URL"] do
    test "the release refuses to start with #{name} unset" do
      assert_raise RuntimeError, ~r/#{unquote(name)}/, fn ->
        read(:prod, Map.delete(@required, unquote(name)))
      end
    end

    for blank <- ["", " ", "   ", "\t\n"] do
      test "the release refuses to start with #{name} of #{inspect(blank)}" do
        assert_raise RuntimeError, ~r/#{unquote(name)}/, fn ->
          read(:prod, Map.put(@required, unquote(name), unquote(blank)))
        end
      end
    end
  end
end
