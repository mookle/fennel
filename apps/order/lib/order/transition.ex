defmodule Order.Transition do
  @moduledoc """
  The Order state machine (`docs/services/order.md`), and the only code that
  writes an Order's status history.

  An Order takes `placed` when it is created, and from `placed` it can change
  to `accepted`, `rejected` or `cancelled`. Every other change is refused,
  and stores nothing. Each status is a new row of
  `Order.Schema.OrderStatusHistory`, and the latest row is the Order's status
  (ADR-0019).

  Each function locks the Order's row, reads its latest status and inserts
  the new row in one transaction, so two changes to one Order never both
  pass the check. The new row's time is the current time, or a microsecond
  after the latest row's when the clock reads no later than that, so the
  latest row is always the one with the latest time.
  """

  import Ecto.Query

  alias Order.Repo
  alias Order.Schema
  alias Order.Schema.OrderStatusHistory

  @changes %{placed: [:accepted, :rejected, :cancelled]}

  @type refusal :: {:refused, OrderStatusHistory.status() | nil, OrderStatusHistory.status()}

  @doc """
  Records `placed` as the first status of the Order `order_id`. Refuses when
  the Order has a status already.
  """
  @spec place(Ecto.UUID.t()) :: {:ok, OrderStatusHistory.t()} | {:error, refusal | :not_found}
  def place(order_id), do: record(order_id, :placed, nil)

  @doc """
  Changes the status of the Order `order_id` to `status`, with `reason`.

  Returns `{:error, {:refused, from, status}}`, and stores nothing, unless
  the change is from `placed` to `accepted`, `rejected` or `cancelled`, or
  `status` is `placed` and the Order has no status yet, as `place/1` does.
  Returns `{:error, :not_found}` when there is no such Order.
  """
  @spec change(Ecto.UUID.t(), OrderStatusHistory.status(), String.t() | nil) ::
          {:ok, OrderStatusHistory.t()} | {:error, refusal | :not_found}
  def change(order_id, status, reason \\ nil), do: record(order_id, status, reason)

  @doc "Whether an Order may change from `from` to `to`. `from` is `nil` for a new Order."
  @spec allowed?(OrderStatusHistory.status() | nil, OrderStatusHistory.status()) :: boolean()
  def allowed?(nil, :placed), do: true
  def allowed?(from, to), do: to in Map.get(@changes, from, [])

  @doc "The latest status row of each Order in `order_ids`, keyed by `order_id`."
  @spec latest([Ecto.UUID.t()]) :: %{Ecto.UUID.t() => OrderStatusHistory.t()}
  def latest(order_ids) do
    from(h in OrderStatusHistory,
      where: h.order_id in ^order_ids,
      distinct: h.order_id,
      order_by: [asc: h.order_id, desc: h.created_at, desc: h.id]
    )
    |> Repo.all()
    |> Map.new(&{&1.order_id, &1})
  end

  defp record(order_id, status, reason) do
    Repo.transact(fn ->
      with :ok <- lock(order_id) do
        latest = Map.get(latest([order_id]), order_id)
        from = latest && latest.status

        if allowed?(from, status) do
          {:ok,
           Repo.insert!(%OrderStatusHistory{
             id: UUIDv7.generate(),
             order_id: order_id,
             status: status,
             reason: reason,
             created_at: time_after(latest)
           })}
        else
          {:error, {:refused, from, status}}
        end
      end
    end)
  end

  defp lock(order_id) do
    case Repo.one(
           from(o in Schema.Order, where: o.id == ^order_id, select: o.id, lock: "FOR UPDATE")
         ) do
      nil -> {:error, :not_found}
      _id -> :ok
    end
  end

  defp time_after(nil), do: now()

  defp time_after(%OrderStatusHistory{created_at: previous}) do
    now = now()

    if DateTime.after?(now, previous), do: now, else: DateTime.add(previous, 1, :microsecond)
  end

  defp now, do: DateTime.utc_now() |> DateTime.truncate(:microsecond)
end
