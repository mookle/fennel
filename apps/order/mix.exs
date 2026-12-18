defmodule Order.MixProject do
  use Mix.Project

  def project do
    [
      app: :order,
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
      mod: {Order.Application, []}
    ]
  end

  # The tests compile their support modules, and the release leaves them out.
  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:bandit, "~> 1.15"},
      {:plug, "~> 1.20"},
      {:ecto_sql, "~> 3.15"},
      {:postgrex, "~> 0.23.0"},
      # The consumer of purchase.submitted, and the publisher of
      # order.accepted, on RabbitMQ (ADR-0006).
      {:broadway, "~> 1.3"},
      {:broadway_rabbitmq, "~> 0.8.2"},
      {:amqp, "~> 4.3"},
      # Generates the UUIDv7 of each Order, status row and envelope (ADR-0024).
      {:uuidv7, "~> 1.0"},
      # The tests validate the event data against contracts/events.md.
      {:jsv, "~> 0.28.2", only: :test}
    ]
  end
end
