defmodule Cart.UserCart do
  @moduledoc """
  The Cart of one user, held in a process of its own (ADR-0012).

  A user has one Cart, and its key is the `user_id`, with no cart id. Each
  process registers under its `user_id` in `Cart.Registry`, which has unique
  keys, and runs under the `Cart.UserCartSupervisor` `DynamicSupervisor`. The
  process holds the Cart's lines, and nothing else in `cart` holds them. Each
  line is a CartItem: the `sku_id`, the `shop_id` that `product` gave for it,
  and the quantity. The lines are a map from `sku_id` to the line's `shop_id`
  and quantity.

  The first add for a user starts the process with that line, so a Cart never
  holds no lines. When two first adds race, one starts the process and the
  other adds to it.

  Checkout runs inside the process, as one call (`checkout/1`), so the lines
  it reads are the lines it submits. Calls to the process wait their turn, so
  an add or a checkout made while a checkout runs waits for it to end. When
  checkout succeeds, the process drops its name from the Registry, replies,
  and stops with a normal exit, so the user has no Cart. An add that waited
  behind it then starts the user's next Cart, and a checkout that waited
  behind it finds no Cart. A checkout that fails leaves the Cart unchanged.

  The process lives until `cart` restarts, until a checkout succeeds, or
  until it exits. It is not restarted after an abnormal exit, because a
  restart would bring it back empty under the same name. The Cart is gone,
  and the user's next add starts a new one.
  """

  use GenServer, restart: :temporary

  @registry Cart.Registry
  @supervisor Cart.UserCartSupervisor

  # The most distinct SKUs a Cart holds, which matches the 100-id limit of
  # product's GET /skus:batchGet, so checkout can resolve a Cart in one call.
  @max_lines 100

  # How many times an add starts or finds the process again after it found
  # one that had exited.
  @attempts 3

  @doc "The most distinct SKUs a Cart holds."
  def max_lines, do: @max_lines

  @typedoc "A line of a Cart, keyed by its `sku_id` in `t:lines/0`."
  @type line :: %{shop_id: String.t(), quantity: pos_integer()}

  @typedoc "The lines of a Cart, a map from `sku_id` to its line."
  @type lines :: %{String.t() => line()}

  @typedoc "A CartItem: one line of a Cart, with its `sku_id`."
  @type item :: %{sku_id: String.t(), shop_id: String.t(), quantity: pos_integer()}

  @doc """
  Adds `quantity` of `sku_id`, an SKU of the shop `shop_id`, to the Cart of
  `user_id`, and starts the Cart when the user has none.

  An SKU the Cart already holds gets `quantity` added to its line, and the
  line takes `shop_id`, the one `product` gave on this add. Returns
  `{:ok, item}`, the line the Cart now holds of `sku_id`, or
  `{:error, :cart_full}` when the Cart holds `max_lines/0` distinct SKUs and
  not `sku_id`, which leaves the Cart unchanged.
  """
  @spec add(String.t(), String.t(), String.t(), pos_integer()) ::
          {:ok, item()} | {:error, :cart_full}
  def add(user_id, sku_id, shop_id, quantity)
      when is_binary(user_id) and is_binary(sku_id) and is_binary(shop_id) and
             is_integer(quantity) and quantity > 0 do
    start_or_add(user_id, sku_id, %{shop_id: shop_id, quantity: quantity}, @attempts)
  end

  defp start_or_add(user_id, sku_id, line, attempts) do
    spec = {__MODULE__, user_id: user_id, line: {sku_id, line}}

    case DynamicSupervisor.start_child(@supervisor, spec) do
      {:ok, _pid} ->
        {:ok, item(sku_id, line)}

      {:error, {:already_started, pid}} ->
        try do
          # No timeout: the add waits behind any checkout of the Cart, which
          # ends within the bounds of its call to product and its publish.
          GenServer.call(pid, {:add, sku_id, line}, :infinity)
        catch
          # The process exited before it answered, after a checkout or for
          # any other reason, and the Registry may still name it. The process
          # is not restarted, so the Cart is gone, and the add starts a new
          # one. A timeout would leave the process running with the add still
          # to take, so it is never retried.
          :exit, {reason, _} when reason != :timeout and attempts > 1 ->
            start_or_add(user_id, sku_id, line, attempts - 1)
        end
    end
  end

  defp item(sku_id, line), do: Map.put(line, :sku_id, sku_id)

  @doc "The process of the Cart of `user_id`, or `nil` when the user has none."
  @spec whereis(String.t()) :: pid() | nil
  def whereis(user_id) do
    case Registry.lookup(@registry, user_id) do
      [{pid, _}] -> if Process.alive?(pid), do: pid
      [] -> nil
    end
  end

  @doc """
  The lines of the Cart of `user_id`, or `nil` when the user has no Cart.
  """
  @spec lines(String.t()) :: lines() | nil
  def lines(user_id) do
    case whereis(user_id) do
      nil ->
        nil

      pid ->
        try do
          GenServer.call(pid, :lines, :infinity)
        catch
          :exit, {reason, _} when reason in [:noproc, :normal] -> nil
        end
    end
  end

  @doc """
  Checks out the Cart of `user_id` with `Cart.Checkout.submit/2`, inside the
  Cart's process.

  Returns `{:ok, purchase_id}` once the broker confirms the event, and the
  user then has no Cart. Returns `{:error, :cart_not_found}` when the user
  has no Cart, or when the Cart is gone before its turn comes, as it is after
  another checkout of it succeeds. Returns the `{:error, reason}` of
  `Cart.Checkout.submit/2` otherwise, which leaves the Cart unchanged.
  """
  @spec checkout(String.t()) ::
          {:ok, String.t()} | {:error, :cart_not_found | Cart.Checkout.error()}
  def checkout(user_id) do
    case whereis(user_id) do
      nil ->
        {:error, :cart_not_found}

      pid ->
        try do
          # No timeout, so the router never gives up before the process
          # answers. The process ends each checkout within the bounds of its
          # call to product and its publish.
          GenServer.call(pid, :checkout, :infinity)
        catch
          # The process exited before it answered, and is not restarted, so
          # the user has no Cart. A timeout would leave the process running,
          # so it is not a missing Cart.
          :exit, {reason, _} when reason != :timeout -> {:error, :cart_not_found}
        end
    end
  end

  @doc false
  def start_link(opts) do
    user_id = Keyword.fetch!(opts, :user_id)
    line = Keyword.fetch!(opts, :line)

    GenServer.start_link(__MODULE__, {user_id, line},
      name: {:via, Registry, {@registry, user_id}}
    )
  end

  @impl true
  def init({user_id, {sku_id, line}}), do: {:ok, %{user_id: user_id, lines: %{sku_id => line}}}

  @impl true
  def handle_call({:add, sku_id, line}, _from, %{lines: lines} = state) do
    case lines do
      %{^sku_id => %{quantity: held}} ->
        line = %{line | quantity: held + line.quantity}
        {:reply, {:ok, item(sku_id, line)}, put_line(state, sku_id, line)}

      _ when map_size(lines) >= @max_lines ->
        {:reply, {:error, :cart_full}, state}

      _ ->
        {:reply, {:ok, item(sku_id, line)}, put_line(state, sku_id, line)}
    end
  end

  def handle_call(:lines, _from, state), do: {:reply, state.lines, state}

  def handle_call(:checkout, _from, state) do
    case Cart.Checkout.submit(state.user_id, state.lines) do
      {:ok, _purchase_id} = reply ->
        # The name goes before the reply, so the user has no Cart once the
        # client has its 202, and the next add starts a new Cart rather than
        # find this process.
        Registry.unregister(@registry, state.user_id)
        {:stop, :normal, reply, state}

      {:error, _reason} = error ->
        {:reply, error, state}
    end
  end

  defp put_line(state, sku_id, line), do: %{state | lines: Map.put(state.lines, sku_id, line)}
end
