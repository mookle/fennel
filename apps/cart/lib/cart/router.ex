defmodule Cart.Router do
  @moduledoc """
  The HTTP routes of the `cart` service.

  `/healthz` sits outside `/v1` and takes no auth, so Compose and an operator
  can probe the service without a token. The `/v1` routes take no auth either,
  so any client can write to any user's Cart.

  A user has one Cart, and the path names the user, not the Cart. The
  `user_id` is any non-empty path segment, as the router decodes it, compared
  exactly. The router and the HTTP layer hold no Cart state: each Cart is a
  `Cart.UserCart` process.

  The add, `POST /v1/users/{user_id}/cart/items`, validates its body with
  `Cart.ItemRequest`, and answers 400 `invalid_request` without a call to
  `product` when the body is invalid. It then resolves the SKU with one call
  to `GET /skus:batchGet` on `product`, through `Cart.ProductClient`, and only
  then adds the line, with the `shop_id` that `product` gave, to the user's
  Cart. It replies with the CartItem the Cart now holds: the `sku_id`, the
  `shop_id` and the quantity. The user's first successful add
  creates the Cart, and a failed add creates none. When `product` does not
  resolve the SKU, the add answers 422 `unknown_sku`. When the Cart already
  holds `Cart.UserCart.max_lines/0` distinct SKUs and not this one, it answers
  422 `cart_full`. When the call to `product` fails, or its entry for the SKU
  holds no `shop_id`, it answers 502 `product_unavailable`. A failed add leaves the Cart unchanged.

  Checkout, `POST /v1/users/{user_id}/cart/checkout`, is still a facade. It
  reads no Cart and leaves any Cart unchanged, for any `user_id`. It publishes
  one `purchase.submitted` event to the `fennel.events` exchange through
  `Cart.Checkout`, with fixed `data`, waits for the broker's confirm, and only
  then returns 202 with the fixed `purchase_id`. When the broker nacks the
  message, sends no confirm within 5 seconds, or `cart` holds no connection to
  it, checkout fails with 502 and the error code `broker_unavailable`.
  `Cart.Broker` holds the connection, and reads the broker URL from
  `FENNEL_CART_AMQP_URL` in the release. Checkout does not call `product`, and
  the add publishes nothing.
  """

  use Plug.Router

  plug(:match)
  plug(:dispatch)

  @doc "The purchase id that checkout returns."
  def purchase_id, do: Cart.Checkout.purchase_id()

  get "/healthz" do
    send_json(conn, 200, %{status: "ok"})
  end

  post "/v1/users/:user_id/cart/items" do
    case read_body(conn) do
      {:ok, body, conn} ->
        add(conn, user_id, body)

      # A body larger than read_body/1 takes, 8 MB, is not read whole, so it
      # cannot be decoded. A body that cannot be read is no JSON object either.
      {:more, _partial, conn} ->
        send_error(conn, 400, "invalid_request", "The request body is not a JSON object.")

      {:error, _reason} ->
        send_error(conn, 400, "invalid_request", "The request body is not a JSON object.")
    end
  end

  post "/v1/users/:_user_id/cart/checkout" do
    case Cart.Checkout.submit() do
      {:ok, purchase_id} ->
        send_json(conn, 202, %{purchase_id: purchase_id})

      {:error, _reason} ->
        send_error(
          conn,
          502,
          "broker_unavailable",
          "The message broker is unavailable or did not confirm the purchase."
        )
    end
  end

  match _ do
    send_resp(conn, 404, "")
  end

  # Validates the body before anything else, and resolves the SKU before it
  # touches the Cart, so a failed add creates no Cart and changes none.
  defp add(conn, user_id, body) do
    with {:ok, item} <- Cart.ItemRequest.parse(body),
         {:product, {:ok, shop_id}} <- {:product, Cart.ProductClient.resolve(item.sku_id)},
         {:ok, cart_item} <- Cart.UserCart.add(user_id, item.sku_id, shop_id, item.quantity) do
      send_json(conn, 201, cart_item)
    else
      {:error, :not_json} ->
        send_error(conn, 400, "invalid_request", "The request body is not a JSON object.")

      {:error, {:invalid, details}} ->
        send_error(conn, 400, "invalid_request", "The request body is invalid.", details)

      {:product, {:error, :unknown_sku}} ->
        send_error(conn, 422, "unknown_sku", "The product service does not know the SKU.")

      {:product, {:error, _reason}} ->
        send_error(
          conn,
          502,
          "product_unavailable",
          "The product service is unavailable or rejected the request."
        )

      {:error, :cart_full} ->
        send_error(
          conn,
          422,
          "cart_full",
          "The cart holds #{Cart.UserCart.max_lines()} SKUs, the most it can hold."
        )
    end
  end

  defp send_error(conn, status, code, message, details \\ nil) do
    body = %{code: code, message: message}
    body = if details, do: Map.put(body, :details, details), else: body
    send_json(conn, status, body)
  end

  defp send_json(conn, status, body) do
    # JSON defines no charset parameter (RFC 8259), so the header carries none.
    conn
    |> put_resp_content_type("application/json", nil)
    |> send_resp(status, JSON.encode!(body))
  end
end
