defmodule Order.MixProject do
  use Mix.Project

  def project do
    [
      app: :order,
      version: "0.1.0",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      deps: deps()
    ]
  end

  def application do
    [
      extra_applications: [:logger],
      mod: {Order.Application, []}
    ]
  end

  defp deps do
    [
      {:bandit, "~> 1.15"},
      {:plug, "~> 1.20"},
      {:ecto_sql, "~> 3.15"},
      {:postgrex, "~> 0.23.0"}
    ]
  end
end
