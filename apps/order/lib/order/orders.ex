defmodule Order.Orders do
  @moduledoc """
  Creates the Orders of a Purchase, and reads them back.

  The rule "one Purchase becomes one Order per shop" lives here and nowhere
  else (ADR-0011).
  """

  import Ecto.Query

  alias Order.{Purchase, Repo, Transition}
  alias Order.Schema
  alias Order.Schema.{OrderSku, OrderStatusHistory, ProcessedEvent}

  @doc """
  Creates one Order for each `shop_id` of the Purchase's lines, in one
  transaction, unless `order` has handled the Purchase already.

  For a new Purchase it stores each Order with its OrderSku snapshots and a
  `placed` status, and the `purchase_id` in `processed_events`, and returns
  `{:ok, :created}`. For a redelivery, a Purchase whose `purchase_id` is in
  `processed_events`, it stores nothing and returns `{:ok, :redelivery}`,
  whatever the Purchase holds.

  The insert into `processed_events` is the dedupe: a conflict on its key
  means a redelivery. An exception from the database rolls back every write
  and propagates.
  """
  @spec create(Purchase.t()) :: {:ok, :created | :redelivery}
  def create(%Purchase{} = purchase) do
    now = DateTime.utc_now() |> DateTime.truncate(:microsecond)

    Repo.transact(fn ->
      case Repo.insert_all(
             ProcessedEvent,
             [%{purchase_id: purchase.purchase_id, processed_at: now}],
             on_conflict: :nothing
           ) do
        {0, _} ->
          {:ok, :redelivery}

        {1, _} ->
          purchase.lines
          |> Enum.group_by(& &1.shop_id)
          |> Enum.sort()
          |> Enum.each(fn {shop_id, lines} -> insert_order(purchase, shop_id, lines, now) end)

          {:ok, :created}
      end
    end)
  end

  defp insert_order(purchase, shop_id, lines, now) do
    order =
      Repo.insert!(%Schema.Order{
        id: UUIDv7.generate(),
        purchase_id: purchase.purchase_id,
        user_id: purchase.user_id,
        shop_id: shop_id,
        delivery_address: Purchase.delivery_address(purchase),
        created_at: now
      })

    costs = Map.new(purchase.shipping.lines, &{&1.sku_id, &1.cost})

    skus =
      for line <- lines do
        %{
          order_id: order.id,
          sku_id: line.sku_id,
          sku_code: line.sku_code,
          name: line.name,
          description: line.description,
          unit_price: Decimal.new(line.unit_price),
          currency: line.currency,
          quantity: line.quantity,
          line_shipping_cost: Decimal.new(Map.fetch!(costs, line.sku_id)),
          created_at: now
        }
      end

    Repo.insert_all(OrderSku, skus)

    # The Order is new and the transaction holds its row, so placing it
    # cannot be refused; a refusal raises and rolls back every write.
    {:ok, _placed} = Transition.place(order.id)
  end

  @doc """
  The Orders of `purchase_id`, ordered by `shop_id`, each with its OrderSkus
  ordered by `sku_id`, as `{order, status}`, where `status` is the Order's
  latest `Order.Schema.OrderStatusHistory` row.
  """
  @spec of_purchase(Ecto.UUID.t()) :: [{Schema.Order.t(), OrderStatusHistory.t()}]
  def of_purchase(purchase_id) do
    orders =
      from(o in Schema.Order,
        where: o.purchase_id == ^purchase_id,
        order_by: o.shop_id,
        preload: [skus: ^from(s in OrderSku, order_by: s.sku_id)]
      )
      |> Repo.all()

    latest = Transition.latest(Enum.map(orders, & &1.id))
    Enum.map(orders, &{&1, Map.fetch!(latest, &1.id)})
  end
end
