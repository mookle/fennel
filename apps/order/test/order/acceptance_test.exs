defmodule Order.AcceptanceTest do
  use ExUnit.Case, async: true

  @moduletag :capture_log

  import Ecto.Query
  import Order.Purchases

  alias Order.{Acceptance, Orders, Repo, Transition}
  alias Order.Schema.OrderStatusHistory

  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Repo)
  end

  defp created(data \\ data()) do
    {:ok, :created} = Orders.create(purchase!(data))
    data["purchase_id"]
  end

  defp history(order_id) do
    Repo.all(
      from(h in OrderStatusHistory,
        where: h.order_id == ^order_id,
        order_by: [h.created_at, h.id]
      )
    )
  end

  defp orders(purchase_id), do: Enum.map(Orders.of_purchase(purchase_id), &elem(&1, 0))

  test "the policy of this build accepts every Order" do
    purchase_id = created(data() |> add_line("shop_9", 1))

    for order <- orders(purchase_id) do
      assert Acceptance.policy(order) == :accept
    end
  end

  describe "line 6: with the policy of this build" do
    test "each placed Order stores one accepted row with a null reason, as its latest status" do
      purchase_id = created(data() |> add_line("shop_9", 1))
      assert :ok = Acceptance.run(purchase_id)

      orders = Orders.of_purchase(purchase_id)
      assert length(orders) == 3

      for {order, latest} <- orders do
        assert latest.status == :accepted
        assert [placed, accepted] = history(order.id)
        assert {placed.status, placed.reason} == {:placed, nil}
        assert {accepted.status, accepted.reason} == {:accepted, nil}
      end
    end

    test "line 3: the placed row is earlier than the accepted row" do
      purchase_id = created()
      Acceptance.run(purchase_id)

      for order <- orders(purchase_id) do
        [placed, accepted] = history(order.id)
        assert DateTime.compare(placed.created_at, accepted.created_at) == :lt
      end
    end
  end

  describe "line 9: a policy that rejects" do
    test "an Order it rejects stores one rejected row with its reason, and no accepted row" do
      purchase_id = created()

      reject_42 = fn order ->
        if order.shop_id == "shop_42", do: {:reject, "out of stock"}, else: :accept
      end

      assert :ok = Acceptance.run(purchase_id, reject_42)

      [{order_42, latest_42}, {order_7, latest_7}] = Orders.of_purchase(purchase_id)

      assert latest_42.status == :rejected

      assert Enum.map(history(order_42.id), &{&1.status, &1.reason}) ==
               [{:placed, nil}, {:rejected, "out of stock"}]

      # The Purchase's other Order is accepted as line 6 says.
      assert latest_7.status == :accepted

      assert Enum.map(history(order_7.id), &{&1.status, &1.reason}) ==
               [{:placed, nil}, {:accepted, nil}]
    end

    test "a policy that rejects every Order leaves none accepted" do
      purchase_id = created()
      assert :ok = Acceptance.run(purchase_id, fn _order -> {:reject, "closed"} end)

      for {order, latest} <- Orders.of_purchase(purchase_id) do
        assert latest.status == :rejected
        refute Enum.any?(history(order.id), &(&1.status == :accepted))
      end
    end
  end

  describe "line 12: on a redelivery" do
    test "each Order still placed is accepted" do
      # A crash between creation and acceptance leaves the Orders placed.
      data = data()
      purchase_id = created(data)
      assert Enum.all?(Orders.of_purchase(purchase_id), &(elem(&1, 1).status == :placed))

      assert {:ok, :redelivery} = Orders.create(purchase!(data))
      assert :ok = Acceptance.run(purchase_id)

      assert Enum.all?(Orders.of_purchase(purchase_id), &(elem(&1, 1).status == :accepted))
    end

    test "an Order no longer placed keeps its status, and stores no row" do
      purchase_id = created()
      [order_42, order_7] = orders(purchase_id)
      {:ok, _} = Transition.change(order_42.id, :accepted)
      {:ok, _} = Transition.change(order_7.id, :rejected, "closed")
      before = Enum.map([order_42, order_7], &history(&1.id))

      assert :ok = Acceptance.run(purchase_id, fn _order -> flunk("the policy ran") end)

      assert Enum.map([order_42, order_7], &history(&1.id)) == before
    end
  end
end
