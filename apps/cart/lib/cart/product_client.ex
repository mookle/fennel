defmodule Cart.ProductClient do
  @moduledoc """
  The HTTP client for the `product` API, and the one place in `cart` that
  calls it.

  It reads the base URL and the bearer token from the `:product_url` and
  `:product_token` application config. It merges any `:product_req_options`
  into each request, which only the tests set, to stub `product` and to shorten
  the retry waits.

  Each call ends within the `:product_deadline` of its start, 10 seconds in
  the release, counting every attempt, retry and wait. The call runs in a task
  under `Cart.TaskSupervisor`, and a call with no answer by the deadline is
  stopped and fails. Within that limit, an attempt waits at most 2 seconds to
  connect and 2.5 seconds for the response. A GET whose failure Req counts as
  transient (a 408, 429, 500, 502, 503 or 504 response, or a timeout, refused
  or closed connection) goes out up to three times, after waits of half a
  second and one second, before it fails. The waits ignore any `Retry-After`
  header. Any other failure, such as a 400, a 401, a 501 or a host name that
  does not resolve, fails on the first attempt. `apps/cart/README.md` gives
  the timings.

  `resolve_all/2` and `resolve/1` also read the answer, and refuse one that
  breaks the contract's `SkuBatch` schema in a way that `cart` cannot use.
  """

  require Logger

  # The bounds of one attempt, and the retries, all of which fit inside the
  # deadline: three attempts of 2.5 seconds each and waits of 1.5 seconds in
  # all take 9 seconds. The deadline stops any call that takes longer, such as
  # one whose attempt first waits 2 seconds to connect.
  @connect_timeout 2_000
  @receive_timeout 2_500
  @max_retries 2
  @first_retry_delay 500

  @typedoc """
  Reads the fields a caller needs from `product`'s entry for one SKU. It
  returns `{:ok, value}`, or `{:error, field}` with the name of the first
  field that is missing or holds a value of the wrong type.
  """
  @type entry_reader :: (map() -> {:ok, term()} | {:error, String.t()})

  @doc """
  Resolves the one SKU `sku_id` with `resolve_all/2`, and gives its
  `shop_id`.

  Returns `{:ok, shop_id}` when `product` resolves the SKU, and
  `{:error, :unknown_sku}` when its usable answer holds no entry for it,
  whether it lists the id in `missing` or not. Returns
  `{:error, :bad_response}` for an unusable answer, `shop_id` being the one
  field the entry must hold as a string, and the `{:error, reason}` of
  `batch_get/1` for a failed call.
  """
  @spec resolve(String.t()) ::
          {:ok, String.t()} | {:error, :unknown_sku | :bad_response | term()}
  def resolve(sku_id) when is_binary(sku_id) do
    case resolve_all([sku_id], &read_shop_id/1) do
      {:ok, %{^sku_id => shop_id}} -> {:ok, shop_id}
      {:ok, _resolved} -> {:error, :unknown_sku}
      {:error, reason} -> {:error, reason}
    end
  end

  defp read_shop_id(%{"shop_id" => shop_id}) when is_binary(shop_id), do: {:ok, shop_id}
  defp read_shop_id(_entry), do: {:error, "shop_id"}

  @doc """
  Resolves `sku_ids` with `batch_get/1`, in one call, and reads each entry
  with `read_entry`.

  Returns `{:ok, resolved}`, a map from each id of `sku_ids` that `product`'s
  `items` hold to what `read_entry` reads from its entry. An id that the
  `items` lack is not in the map, whether `product` lists it in `missing` or
  not.

  Returns `{:error, :bad_response}` when `product` answers 200 but its answer
  is unusable, and logs once at warning level which rule it broke. The
  answer is unusable when its body has no `items` list, when an element of
  `items` has no `sku_id` string, when one `sku_id` appears more than once in
  `items`, or when `read_entry` fails on the entry for an id of `sku_ids`. An
  entry for any other id is not read. Returns the `{:error, reason}` of
  `batch_get/1` for a failed call.
  """
  @spec resolve_all([String.t()], entry_reader()) ::
          {:ok, %{String.t() => term()}} | {:error, :bad_response | term()}
  def resolve_all(sku_ids, read_entry) when is_list(sku_ids) and is_function(read_entry, 1) do
    with {:ok, body} <- batch_get(sku_ids),
         {:ok, items} <- items(body),
         {:ok, entries} <- entries(items),
         {:ok, resolved} <- read_entries(entries, sku_ids, read_entry) do
      {:ok, resolved}
    else
      {:unusable, rule} ->
        Logger.warning("product batchGet answer unusable: #{rule}")
        {:error, :bad_response}

      {:error, reason} ->
        {:error, reason}
    end
  end

  defp items(%{"items" => items}) when is_list(items), do: {:ok, items}
  defp items(_body), do: {:unusable, "the body has no items list"}

  # Each element of items, keyed by its sku_id.
  defp entries(items) do
    Enum.reduce_while(items, {:ok, %{}}, fn
      %{"sku_id" => sku_id} = entry, {:ok, acc} when is_binary(sku_id) ->
        if Map.has_key?(acc, sku_id),
          do: {:halt, {:unusable, "the sku_id #{sku_id} appears more than once in items"}},
          else: {:cont, {:ok, Map.put(acc, sku_id, entry)}}

      _element, _acc ->
        {:halt, {:unusable, "an element of items has no sku_id string"}}
    end)
  end

  defp read_entries(entries, sku_ids, read_entry) do
    Enum.reduce_while(sku_ids, {:ok, %{}}, fn sku_id, {:ok, acc} ->
      case Map.fetch(entries, sku_id) do
        :error ->
          {:cont, {:ok, acc}}

        {:ok, entry} ->
          case read_entry.(entry) do
            {:ok, value} ->
              {:cont, {:ok, Map.put(acc, sku_id, value)}}

            {:error, field} ->
              rule = "the entry for #{sku_id} lacks #{field} or holds it with the wrong type"
              {:halt, {:unusable, rule}}
          end
      end
    end)
  end

  @doc """
  Resolves `sku_ids` with `GET /skus:batchGet`, in one call.

  Returns `{:ok, body}` when `product` answers 200 within the deadline, with
  the body as Req decodes it. Any other outcome is a failed call, which it
  logs once at warning level and returns as `{:error, reason}`:
  `{:status, status}` for a response, the exception for a transport error,
  `:deadline` for a call with no answer by the deadline, and `{:exit, reason}`
  for a call whose task exits.
  """
  @spec batch_get([String.t()]) ::
          {:ok, term()}
          | {:error, {:status, integer()} | Exception.t() | :deadline | {:exit, term()}}
  def batch_get(sku_ids) when is_list(sku_ids) do
    request =
      Req.new(
        base_url: Application.fetch_env!(:cart, :product_url),
        url: "/skus:batchGet",
        auth: {:bearer, Application.fetch_env!(:cart, :product_token)},
        # One sku_ids parameter per id (the contract's form style, exploded).
        params: Enum.map(sku_ids, &{:sku_ids, &1}),
        connect_options: [timeout: @connect_timeout],
        receive_timeout: @receive_timeout,
        max_retries: @max_retries,
        retry_delay: &retry_delay/1
      )
      |> Req.merge(Application.get_env(:cart, :product_req_options, []))

    deadline = Application.fetch_env!(:cart, :product_deadline)
    task = Task.Supervisor.async_nolink(Cart.TaskSupervisor, fn -> Req.get(request) end)

    case Task.yield(task, deadline) || Task.shutdown(task, :brutal_kill) do
      {:ok, {:ok, %Req.Response{status: 200, body: body}}} ->
        {:ok, body}

      {:ok, {:ok, %Req.Response{status: status}}} ->
        # The status alone, never the request, so the token stays out of the
        # log.
        Logger.warning("product batchGet failed: status #{status}")
        {:error, {:status, status}}

      {:ok, {:error, exception}} ->
        Logger.warning("product batchGet failed: #{Exception.message(exception)}")
        {:error, exception}

      {:exit, reason} ->
        # The reason can hold the request, and so the token, so the log line
        # leaves it out.
        Logger.warning("product batchGet failed: the call exited")
        {:error, {:exit, reason}}

      nil ->
        Logger.warning("product batchGet failed: no answer within #{deadline} ms")
        {:error, :deadline}
    end
  end

  # Half a second before the first retry, and twice as long before each one
  # after it.
  defp retry_delay(retry_count), do: @first_retry_delay * Integer.pow(2, retry_count)
end
