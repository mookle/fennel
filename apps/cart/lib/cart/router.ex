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
  422 `cart_full`. When the call to `product` fails, it answers 502
  `product_unavailable`. When `product` answers 200 but its answer is
  unusable, as `Cart.ProductClient.resolve_all/2` defines it, with `shop_id`
  the one field the add needs, it answers 502 `product_bad_response`, before
  it checks for `unknown_sku`. A failed add leaves the Cart unchanged.

  Checkout, `POST /v1/users/{user_id}/cart/checkout`, takes no body, and
  checks out the user's Cart inside its process, through
  `Cart.UserCart.checkout/1` and `Cart.Checkout`. It resolves the Cart's lines
  with one call to `GET /skus:batchGet` on `product`, checks the stock, and
  publishes one `purchase.submitted` event to the `fennel.events` exchange.
  It replies 202 with the `purchase_id` only after the broker confirms the
  event, and the user then has no Cart. It replies 404 `cart_not_found` when
  the user has no Cart, 422 `unknown_sku` when `product` does not resolve an
  SKU of the Cart, 422 `mixed_currency` when the SKUs carry more than one
  currency, and 409 `insufficient_stock` when `product` reports less stock
  than a line holds. `details` lists the `sku_id` of each SKU an
  `unknown_sku` or `insufficient_stock` concerns. It replies 502
  `product_unavailable` when the call to `product` fails, and 502
  `product_bad_response` when `product` answers 200 but its answer is
  unusable, which it checks before any refusal that concerns the Cart. When
  the broker nacks the event, sends no confirm within 5 seconds, or `cart`
  holds no connection to it, checkout replies 502 `broker_unavailable`. `Cart.Broker` holds the connection, and reads the
  broker URL from `FENNEL_CART_AMQP_URL` in the release. A checkout that
  replies anything but 202 leaves the Cart unchanged, and only a
  `broker_unavailable` can follow a publish. The add publishes nothing.
  """

  use Plug.Router

  plug(:match)
  plug(:dispatch)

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

  post "/v1/users/:user_id/cart/checkout" do
    case Cart.UserCart.checkout(user_id) do
      {:ok, purchase_id} ->
        send_json(conn, 202, %{purchase_id: purchase_id})

      {:error, :cart_not_found} ->
        send_error(conn, 404, "cart_not_found", "The user has no cart.")

      {:error, {:unknown_sku, sku_ids}} ->
        send_error(
          conn,
          422,
          "unknown_sku",
          "The product service does not know an SKU in the cart.",
          sku_ids
        )

      {:error, :mixed_currency} ->
        send_error(
          conn,
          422,
          "mixed_currency",
          "The SKUs in the cart carry more than one currency."
        )

      {:error, {:insufficient_stock, sku_ids}} ->
        send_error(
          conn,
          409,
          "insufficient_stock",
          "The product service reports less stock than the cart holds of an SKU.",
          sku_ids
        )

      {:error, :product_unavailable} ->
        send_product_unavailable(conn)

      {:error, :product_bad_response} ->
        send_product_bad_response(conn)

      {:error, :broker_unavailable} ->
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

      {:product, {:error, :bad_response}} ->
        send_product_bad_response(conn)

      {:product, {:error, _reason}} ->
        send_product_unavailable(conn)

      {:error, :cart_full} ->
        send_error(
          conn,
          422,
          "cart_full",
          "The cart holds #{Cart.UserCart.max_lines()} SKUs, the most it can hold."
        )
    end
  end

  defp send_product_unavailable(conn) do
    send_error(
      conn,
      502,
      "product_unavailable",
      "The product service is unavailable or rejected the request."
    )
  end

  defp send_product_bad_response(conn) do
    send_error(
      conn,
      502,
      "product_bad_response",
      "The product service gave an answer that breaks its contract."
    )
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
