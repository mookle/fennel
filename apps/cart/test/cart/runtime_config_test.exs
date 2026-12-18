defmodule Cart.RuntimeConfigTest do
  # The tests change the process environment, so they run alone.
  use ExUnit.Case, async: false

  @runtime Path.expand("../../config/runtime.exs", __DIR__)
  @vars ["FENNEL_CART_PRODUCT_URL", "FENNEL_CART_PRODUCT_TOKEN", "FENNEL_CART_AMQP_URL"]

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

  @all %{
    "FENNEL_CART_PRODUCT_URL" => "http://product:8080/v1",
    "FENNEL_CART_PRODUCT_TOKEN" => "a-token",
    "FENNEL_CART_AMQP_URL" => "amqp://cart:a-password@rabbitmq:5672"
  }

  test "the release reads the product URL and token, and the broker URL" do
    cart = read(:prod, @all)[:cart]

    assert cart[:product_url] == "http://product:8080/v1"
    assert cart[:product_token] == "a-token"
    assert cart[:amqp_url] == "amqp://cart:a-password@rabbitmq:5672"
  end

  test "the release ends each call to product within 10 seconds" do
    config = Path.expand("../../config/config.exs", __DIR__)
    release = Config.Reader.merge(Config.Reader.read!(config, env: :prod), read(:prod, @all))

    assert release[:cart][:product_deadline] == 10_000
  end

  test "the test run needs none of the variables" do
    cart = read(:test, %{})[:cart]

    refute Keyword.has_key?(cart, :product_url)
    refute Keyword.has_key?(cart, :product_token)
    refute Keyword.has_key?(cart, :amqp_url)
  end

  for name <- ["FENNEL_CART_PRODUCT_URL", "FENNEL_CART_PRODUCT_TOKEN", "FENNEL_CART_AMQP_URL"] do
    test "the release refuses to start with #{name} unset" do
      assert_raise RuntimeError, ~r/#{unquote(name)}/, fn ->
        read(:prod, Map.delete(@all, unquote(name)))
      end
    end

    test "the release refuses to start with #{name} empty" do
      assert_raise RuntimeError, ~r/#{unquote(name)}/, fn ->
        read(:prod, Map.put(@all, unquote(name), ""))
      end
    end

    for blank <- [" ", "   ", "\t\n"] do
      test "the release refuses to start with #{name} of only whitespace #{inspect(blank)}" do
        assert_raise RuntimeError, ~r/#{unquote(name)}/, fn ->
          read(:prod, Map.put(@all, unquote(name), unquote(blank)))
        end
      end
    end
  end
end
