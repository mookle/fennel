defmodule Cart.ProductClient do
  @moduledoc """
  The HTTP client for the `product` API, and the one place in `cart` that
  calls it.

  It reads the base URL and the bearer token from the `:product_url` and
  `:product_token` application config. It merges any `:product_req_options`
  into each request, which only the tests set, to stub `product` and to shorten
  the retry waits. The release uses Req's default retries, so a GET whose
  failure Req counts as transient (a 408, 429, 500, 502, 503 or 504 response,
  or a timeout, refused or closed connection) goes out up to four times before
  it fails. Any other failure, such as a 400, a 401, a 501 or a host name that
  does not resolve, fails on the first attempt. `apps/cart/README.md` gives the
  delays.
  """

  require Logger

  @doc """
  Resolves the one SKU `sku_id` with `batch_get/1`, and gives its `shop_id`.

  Returns `{:ok, shop_id}` when `product` answers 200 and its `items` holds an
  entry whose `sku_id` equals `sku_id`, with that entry's `shop_id`, and
  `{:error, :unknown_sku}` when it answers 200 without one, whether it lists
  the id in `missing` or not. Returns `{:error, :no_shop_id}` when the entry's
  `shop_id` is missing or not a string, which breaks the contract's `SkuBatch`
  schema and counts as a failed call, after one warning in the log. Returns
  the `{:error, reason}` of `batch_get/1` for a failed call.
  """
  @spec resolve(String.t()) ::
          {:ok, String.t()}
          | {:error, :unknown_sku | :no_shop_id | {:status, integer()} | Exception.t()}
  def resolve(sku_id) when is_binary(sku_id) do
    case batch_get([sku_id]) do
      {:ok, %{"items" => items}} when is_list(items) ->
        case Enum.find(items, &match?(%{"sku_id" => ^sku_id}, &1)) do
          nil ->
            {:error, :unknown_sku}

          %{"shop_id" => shop_id} when is_binary(shop_id) ->
            {:ok, shop_id}

          _item ->
            Logger.warning("product batchGet failed: the SKU's entry holds no shop_id string")
            {:error, :no_shop_id}
        end

      {:ok, _body} ->
        {:error, :unknown_sku}

      {:error, reason} ->
        {:error, reason}
    end
  end

  @doc """
  Resolves `sku_ids` with `GET /skus:batchGet`.

  Returns `{:ok, body}` when `product` answers 200, with the body as Req
  decodes it. Any other outcome is a failed call, which it logs once at warning
  level and returns as `{:error, reason}`: `{:status, status}` for a response,
  or the exception for a transport error.
  """
  @spec batch_get([String.t()]) :: {:ok, term()} | {:error, {:status, integer()} | Exception.t()}
  def batch_get(sku_ids) when is_list(sku_ids) do
    request =
      Req.new(
        base_url: Application.fetch_env!(:cart, :product_url),
        url: "/skus:batchGet",
        auth: {:bearer, Application.fetch_env!(:cart, :product_token)},
        # One sku_ids parameter per id (the contract's form style, exploded).
        params: Enum.map(sku_ids, &{:sku_ids, &1})
      )
      |> Req.merge(Application.get_env(:cart, :product_req_options, []))

    case Req.get(request) do
      {:ok, %Req.Response{status: 200, body: body}} ->
        {:ok, body}

      {:ok, %Req.Response{status: status}} ->
        # The status alone, never the request, so the token stays out of the
        # log.
        Logger.warning("product batchGet failed: status #{status}")
        {:error, {:status, status}}

      {:error, exception} ->
        Logger.warning("product batchGet failed: #{Exception.message(exception)}")
        {:error, exception}
    end
  end
end
