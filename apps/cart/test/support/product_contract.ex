defmodule Cart.ProductContract do
  @moduledoc """
  Reads the examples in `contracts/product.openapi.yaml`, so the test doubles
  for `product` come from the contract and nothing transcribes them (ADR-0015).
  """

  @path Path.expand("../../../../contracts/product.openapi.yaml", __DIR__)

  @doc "The `value` of the named example under `components.examples`."
  def example!(name) do
    spec = YamlElixir.read_from_file!(@path)

    case get_in(spec, ["components", "examples", name, "value"]) do
      nil -> raise ArgumentError, "#{@path} has no example #{name} with a value"
      value -> value
    end
  end
end
