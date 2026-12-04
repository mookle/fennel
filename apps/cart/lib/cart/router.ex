defmodule Cart.Router do
  @moduledoc """
  The HTTP routes of the `cart` service.

  `/healthz` sits outside `/v1` and takes no auth, so Compose and an operator
  can probe the service without a token.

  The `/v1` routes are a facade at this stage. They hold no state and validate
  no input. Creating a Cart always returns the same cart id, adding a CartItem
  echoes the request's `sku_id` and `quantity`, and checkout always returns the
  same `purchase_id`. `contracts/cart.openapi.yaml` uses the same values in its
  examples.

  Adding a CartItem calls `GET /skus:batchGet` on `product` through
  `Cart.ProductClient`, with the request's `sku_id`, and ignores the answer.
  When `product` is down or rejects the call, the add fails with 502 and the
  error code `product_unavailable`. Creating a Cart and checkout do not call
  `product`.

  Checkout publishes one `purchase.submitted` event to the `fennel.events`
  exchange through `Cart.Checkout`, with fixed `data`, whatever the cart id.
  It waits for the broker's confirm and only then returns 202. When the broker
  nacks the message, sends no confirm within 5 seconds, or `cart` holds no
  connection to it, checkout fails with 502 and the error code
  `broker_unavailable`. `Cart.Broker` holds the connection, and reads the
  broker URL from `FENNEL_CART_AMQP_URL` in the release. Creating a Cart and
  adding a CartItem publish nothing.
  """

  use Plug.Router

  # The fixed cart id the facade returns, a lowercase UUIDv7 string
  # (ADR-0024). Cart.Checkout holds the fixed purchase id.
  @cart_id "019e8a3c-5d20-7a41-9c3e-2b7f1d6e4a80"

  plug(:match)
  plug(Plug.Parsers, parsers: [:json], pass: ["*/*"], json_decoder: JSON)
  plug(:dispatch)

  @doc "The cart id that `POST /v1/carts` returns."
  def cart_id, do: @cart_id

  @doc "The purchase id that `POST /v1/carts/{id}/checkout` returns."
  def purchase_id, do: Cart.Checkout.purchase_id()

  get "/healthz" do
    send_json(conn, 200, %{status: "ok"})
  end

  post "/v1/carts" do
    send_json(conn, 201, %{id: @cart_id})
  end

  post "/v1/carts/:_id/items" do
    item = Map.take(conn.body_params, ["sku_id", "quantity"])

    case Cart.ProductClient.batch_get([sku_id_param(conn.body_params)]) do
      {:ok, _batch} ->
        send_json(conn, 201, item)

      {:error, _reason} ->
        send_json(conn, 502, %{
          code: "product_unavailable",
          message: "The product service is unavailable or rejected the request."
        })
    end
  end

  post "/v1/carts/:_id/checkout" do
    case Cart.Checkout.submit() do
      {:ok, purchase_id} ->
        send_json(conn, 202, %{purchase_id: purchase_id})

      {:error, _reason} ->
        send_json(conn, 502, %{
          code: "broker_unavailable",
          message: "The message broker is unavailable or did not confirm the purchase."
        })
    end
  end

  match _ do
    send_resp(conn, 404, "")
  end

  # cart validates no input, so it passes the sku_id on to product as it came,
  # and product's 400 answers a bad one. A missing sku_id goes as an empty
  # value, and a value that is not a string goes as its JSON text.
  defp sku_id_param(params) do
    case Map.get(params, "sku_id") do
      sku_id when is_binary(sku_id) -> sku_id
      nil -> ""
      other -> JSON.encode!(other)
    end
  end

  defp send_json(conn, status, body) do
    # JSON defines no charset parameter (RFC 8259), so the header carries none.
    conn
    |> put_resp_content_type("application/json", nil)
    |> send_resp(status, JSON.encode!(body))
  end
end
