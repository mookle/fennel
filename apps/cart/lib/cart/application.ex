defmodule Cart.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    opts = [strategy: :one_for_one, name: Cart.Supervisor]
    Supervisor.start_link(children(), opts)
  end

  defp children do
    # The Carts start in every environment, because the tests call the router
    # directly. Each Cart is a process under the DynamicSupervisor, registered
    # under its user_id (Cart.UserCart). Each call to product runs in a task
    # under the Task.Supervisor, so its caller can stop it at the deadline
    # (Cart.ProductClient).
    carts = [
      {Registry, keys: :unique, name: Cart.Registry},
      {DynamicSupervisor, name: Cart.UserCartSupervisor, strategy: :one_for_one},
      {Task.Supervisor, name: Cart.TaskSupervisor}
    ]

    if Application.fetch_env!(:cart, :server) do
      # The broker connection starts before the listener, but connects in the
      # background, so the listener does not wait for the broker.
      carts ++
        [
          Cart.Broker,
          {Bandit, plug: Cart.Router, port: Application.fetch_env!(:cart, :port)}
        ]
    else
      carts
    end
  end
end
