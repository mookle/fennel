defmodule Order.TransitionTest do
  use ExUnit.Case, async: true

  @moduletag :capture_log

  import Ecto.Query
  import Order.Purchases, only: [data: 0, purchase!: 1]

  alias Order.{Repo, Transition}
  alias Order.Schema.OrderStatusHistory

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)

    data = data()
    {:ok, :created} = Order.Orders.create(purchase!(data))
    [{order, _placed} | _] = Order.Orders.of_purchase(data["purchase_id"])
    {:ok, order_id: order.id}
  end

  defp history(order_id) do
    Repo.all(
      from(h in OrderStatusHistory,
        where: h.order_id == ^order_id,
        order_by: [h.created_at, h.id],
        select: {h.status, h.reason}
      )
    )
  end

  # Takes a placed Order to `status`, through the transition.
  defp reach(order_id, :placed), do: order_id

  defp reach(order_id, status) do
    {:ok, _row} = Transition.change(order_id, status, "reached for the test")
    order_id
  end

  describe "line 10: a change from placed" do
    for to <- [:accepted, :rejected, :cancelled] do
      test "to #{to} is stored", %{order_id: order_id} do
        assert {:ok, %OrderStatusHistory{status: unquote(to), reason: "why"}} =
                 Transition.change(order_id, unquote(to), "why")

        assert history(order_id) == [{:placed, nil}, {unquote(to), "why"}]
      end
    end
  end

  describe "line 10: every other change is refused, and stores nothing" do
    for from <- [:placed, :accepted, :rejected, :cancelled],
        to <- [:placed, :accepted, :rejected, :cancelled],
        not (from == :placed and to != :placed) do
      test "from #{from} to #{to}", %{order_id: order_id} do
        reach(order_id, unquote(from))
        before = history(order_id)

        assert Transition.change(order_id, unquote(to)) ==
                 {:error, {:refused, unquote(from), unquote(to)}}

        assert history(order_id) == before
      end
    end

    test "placing an Order a second time", %{order_id: order_id} do
      assert Transition.place(order_id) == {:error, {:refused, :placed, :placed}}
      assert history(order_id) == [{:placed, nil}]
    end
  end

  test "an Order with no status can take only placed" do
    assert Transition.allowed?(nil, :placed)
    refute Transition.allowed?(nil, :accepted)
    refute Transition.allowed?(nil, :rejected)
    refute Transition.allowed?(nil, :cancelled)
  end

  test "a change to an Order that does not exist stores nothing" do
    id = UUIDv7.generate()
    assert Transition.change(id, :accepted) == {:error, :not_found}
    assert history(id) == []
  end

  test "each new row is later than the Order's latest, so the latest row is its status", %{
    order_id: order_id
  } do
    # A placed row stamped in the future stands for a clock that stepped back.
    future = DateTime.utc_now() |> DateTime.add(1, :hour) |> DateTime.truncate(:microsecond)

    Repo.update_all(from(h in OrderStatusHistory, where: h.order_id == ^order_id),
      set: [created_at: future]
    )

    assert {:ok, accepted} = Transition.change(order_id, :accepted)
    assert DateTime.compare(accepted.created_at, future) == :gt
    assert %{^order_id => %{status: :accepted}} = Transition.latest([order_id])
  end
end
