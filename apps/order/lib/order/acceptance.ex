defmodule Order.Acceptance do
  @moduledoc """
  Runs the acceptance policy on each `placed` Order of a Purchase, and
  records its decision through `Order.Transition` (ADR-0016).

  The policy is one function behind one seam: `run/2` takes it as an
  argument, and `Order.Consumer` passes `policy/1` unless it is started with
  another. In this build the policy accepts every Order. A seller-driven or
  rules-driven acceptance replaces that one function.
  """

  alias Order.{Orders, Transition}
  alias Order.Schema

  @typedoc "The policy's decision on an Order: accept it, or reject it with a reason."
  @type decision :: :accept | {:reject, String.t()}

  @typedoc "An acceptance policy."
  @type policy :: (Schema.Order.t() -> decision())

  @doc "The acceptance policy of this build: it accepts every Order."
  @spec policy(Schema.Order.t()) :: decision()
  def policy(%Schema.Order{}), do: :accept

  @doc """
  Runs `policy` on each Order of `purchase_id` whose status is `placed`, in
  order of `shop_id`, and changes the Order to `accepted`, with no reason, or
  to `rejected`, with the reason the policy gave. Each change is a
  transaction of its own. An Order that is no longer `placed` when its change
  runs keeps its status.
  """
  @spec run(Ecto.UUID.t(), policy()) :: :ok
  def run(purchase_id, policy \\ &policy/1) do
    for {order, %{status: :placed}} <- Orders.of_purchase(purchase_id) do
      result =
        case policy.(order) do
          :accept -> Transition.change(order.id, :accepted)
          {:reject, reason} -> Transition.change(order.id, :rejected, reason)
        end

      case result do
        {:ok, _row} -> :ok
        # Another change reached the Order first, and its status stands.
        {:error, {:refused, _from, _to}} -> :ok
      end
    end

    :ok
  end
end
