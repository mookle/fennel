defmodule Cart.MixProject do
  use Mix.Project

  def project do
    [
      app: :cart,
      version: "0.1.0",
      elixir: "~> 1.20",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps()
    ]
  end

  def application do
    [
      extra_applications: [:logger],
      mod: {Cart.Application, []}
    ]
  end

  # The tests compile their support modules, and the release leaves them out.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:bandit, "~> 1.15"},
      {:plug, "~> 1.20"},
      {:req, "~> 0.7.5"},
      # The publisher to RabbitMQ (ADR-0006).
      {:amqp, "~> 4.3"},
      # The UUIDv7 ids that checkout generates: the purchase_id and the
      # envelope id (ADR-0024).
      {:uuidv7, "~> 1.0"},
      # The tests validate the event data against contracts/events.md.
      {:jsv, "~> 0.28.2", only: :test},
      # The tests read the product contract's examples (ADR-0015).
      {:yaml_elixir, "~> 2.12", only: :test}
    ]
  end
end
