defmodule Cart.CartContract do
  @moduledoc """
  Reads the examples in `contracts/cart.openapi.yaml`, so the tests hold the
  service's replies to the contract it publishes.
  """

  @path Path.expand("../../../../contracts/cart.openapi.yaml", __DIR__)

  @doc "The `value` of the named example under `components.examples`."
  def example!(name) do
    spec = YamlElixir.read_from_file!(@path)

    case get_in(spec, ["components", "examples", name, "value"]) do
      nil -> raise ArgumentError, "#{@path} has no example #{name} with a value"
      value -> value
    end
  end
end
