defmodule Cart.RouterTest do
  use ExUnit.Case, async: true

  # A failed call to product logs a warning, which these tests do not read.
  # Cart.ProductClientTest checks the log.
  @moduletag :capture_log

  import Plug.Test
  import Plug.Conn

  @opts Cart.Router.init([])

  # Every call to product in these tests goes to a Req.Test stub. The stub
  # that answers 200 serves the SkuBatch example from the product contract
  # (ADR-0015).
  @sku_batch Cart.ProductContract.example!("SkuBatch")

  defp stub_product(fun), do: Req.Test.stub(Cart.ProductClient, fun)

  defp stub_product_ok, do: stub_product(&Req.Test.json(&1, @sku_batch))

  # Stubs product with a stub that reports each request to the test process
  # as {:product_request, conn}, then answers with `answer`.
  defp stub_product_reporting(answer) do
    test = self()

    stub_product(fn conn ->
      send(test, {:product_request, conn})
      answer.(conn)
    end)
  end

  test "GET /healthz returns 200 with a JSON status" do
    conn = conn(:get, "/healthz") |> Cart.Router.call(@opts)

    assert conn.status == 200
    assert get_resp_header(conn, "content-type") == ["application/json"]
    assert JSON.decode!(conn.resp_body) == %{"status" => "ok"}
  end

  test "GET /healthz needs no Authorization header" do
    conn = conn(:get, "/healthz") |> Cart.Router.call(@opts)

    assert conn.status == 200
  end

  @uuidv7 ~r/^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$/
  @sku_id "0190a1b2-c3d4-7e5f-8a6b-7c8d9e0f1a2b"

  defp post_json(path, body \\ nil) do
    conn =
      case body do
        nil ->
          conn(:post, path)

        body ->
          conn(:post, path, JSON.encode!(body))
          |> put_req_header("content-type", "application/json")
      end

    Cart.Router.call(conn, @opts)
  end

  describe "POST /v1/carts" do
    test "returns 201 with a fixed lowercase UUIDv7 id" do
      conn = post_json("/v1/carts")

      assert conn.status == 201
      assert get_resp_header(conn, "content-type") == ["application/json"]
      assert %{"id" => id} = JSON.decode!(conn.resp_body)
      assert id =~ @uuidv7
      assert id == Cart.Router.cart_id()
    end

    test "returns the same id on every call" do
      first = JSON.decode!(post_json("/v1/carts").resp_body)
      second = JSON.decode!(post_json("/v1/carts").resp_body)

      assert first == second
    end
  end

  describe "POST /v1/carts/:id/items" do
    setup do
      stub_product_ok()
      :ok
    end

    test "returns 201 and echoes sku_id and quantity" do
      conn =
        post_json("/v1/carts/#{Cart.Router.cart_id()}/items", %{sku_id: @sku_id, quantity: 2})

      assert conn.status == 201
      assert get_resp_header(conn, "content-type") == ["application/json"]
      assert JSON.decode!(conn.resp_body) == %{"sku_id" => @sku_id, "quantity" => 2}
    end

    test "echoes the request rather than fixed values" do
      other_sku = "3f2504e0-4f89-41d3-9a0c-0305e82c3301"

      conn =
        post_json("/v1/carts/#{Cart.Router.cart_id()}/items", %{sku_id: other_sku, quantity: 7})

      assert JSON.decode!(conn.resp_body) == %{"sku_id" => other_sku, "quantity" => 7}
    end

    test "answers the same for a cart id that POST /v1/carts never returned" do
      conn =
        post_json("/v1/carts/5b6c7d8e-9f0a-4b1c-8d2e-3f4a5b6c7d8e/items", %{
          sku_id: @sku_id,
          quantity: 2
        })

      assert conn.status == 201
      assert JSON.decode!(conn.resp_body) == %{"sku_id" => @sku_id, "quantity" => 2}
    end
  end

  describe "POST /v1/carts/:id/checkout" do
    test "returns 202 with a fixed lowercase UUIDv7 purchase_id" do
      conn = post_json("/v1/carts/#{Cart.Router.cart_id()}/checkout")

      assert conn.status == 202
      assert get_resp_header(conn, "content-type") == ["application/json"]
      assert %{"purchase_id" => purchase_id} = JSON.decode!(conn.resp_body)
      assert purchase_id =~ @uuidv7
      assert purchase_id == Cart.Router.purchase_id()
    end

    test "returns the same purchase_id on every call, distinct from the cart id" do
      path = "/v1/carts/#{Cart.Router.cart_id()}/checkout"
      first = JSON.decode!(post_json(path).resp_body)
      second = JSON.decode!(post_json(path).resp_body)

      assert first == second
      assert first["purchase_id"] != Cart.Router.cart_id()
    end
  end

  describe "POST /v1/carts/:id/items calls product" do
    @token Application.compile_env!(:cart, :product_token)
    @item_path "/v1/carts/019e8a3c-5d20-7a41-9c3e-2b7f1d6e4a80/items"

    defp add(body \\ %{sku_id: @sku_id, quantity: 2}), do: post_json(@item_path, body)

    defp query_pairs(conn), do: Enum.to_list(URI.query_decoder(conn.query_string))

    defp assert_product_unavailable(conn) do
      assert conn.status == 502
      assert get_resp_header(conn, "content-type") == ["application/json"]
      body = JSON.decode!(conn.resp_body)
      assert %{"code" => "product_unavailable", "message" => message} = body
      assert is_binary(message)
      refute conn.resp_body =~ @token
    end

    test "sends GET <url>/skus:batchGet with one sku_ids parameter, the request's sku_id" do
      stub_product_reporting(&Req.Test.json(&1, @sku_batch))

      add()

      assert_received {:product_request, request}
      assert request.method == "GET"
      assert request.host == "product.test"
      assert request.request_path == "/v1/skus:batchGet"
      assert query_pairs(request) == [{"sku_ids", @sku_id}]
      refute_received {:product_request, _}
    end

    test "sends Authorization: Bearer <configured token>" do
      stub_product_reporting(&Req.Test.json(&1, @sku_batch))

      add()

      assert_received {:product_request, request}
      assert get_req_header(request, "authorization") == ["Bearer #{@token}"]
    end

    test "returns 201 with the echo whatever the 200 body holds" do
      for batch <- [@sku_batch, %{"items" => [], "missing" => [@sku_id]}, %{}] do
        stub_product(&Req.Test.json(&1, batch))

        conn = add()

        assert conn.status == 201
        assert JSON.decode!(conn.resp_body) == %{"sku_id" => @sku_id, "quantity" => 2}
      end
    end

    for status <- [400, 401, 403, 404, 500, 503] do
      test "returns 502 when product answers #{status}" do
        stub_product(fn conn ->
          conn
          |> put_status(unquote(status))
          |> Req.Test.json(%{code: "rejected", message: "no"})
        end)

        assert_product_unavailable(add())
      end
    end

    test "does not retry a 400 or a 401" do
      for status <- [400, 401] do
        stub_product_reporting(&(&1 |> put_status(status) |> Req.Test.json(%{})))

        add()

        assert_received {:product_request, _}
        refute_received {:product_request, _}
      end
    end

    test "returns 502 when product keeps answering 500, after Req's retries" do
      stub_product_reporting(&(&1 |> put_status(500) |> Req.Test.json(%{})))

      assert_product_unavailable(add())

      # Req's default: the first attempt and three retries.
      for _ <- 1..4, do: assert_received({:product_request, _})
      refute_received {:product_request, _}
    end

    test "returns 502 when no connection to product can be made" do
      stub_product(&Req.Test.transport_error(&1, :econnrefused))

      assert_product_unavailable(add())
    end

    test "passes a sku_id that is not a UUID to product, and returns 502 for its 400" do
      stub_product_reporting(&(&1 |> put_status(400) |> Req.Test.json(%{})))

      assert_product_unavailable(add(%{sku_id: "not-a-uuid", quantity: 2}))

      assert_received {:product_request, request}
      assert query_pairs(request) == [{"sku_ids", "not-a-uuid"}]
    end

    test "sends one empty sku_ids parameter for a missing sku_id, and returns 502 for its 400" do
      stub_product_reporting(&(&1 |> put_status(400) |> Req.Test.json(%{})))

      assert_product_unavailable(add(%{quantity: 2}))

      assert_received {:product_request, request}
      assert query_pairs(request) == [{"sku_ids", ""}]
    end

    test "sends a sku_id that is not a string as its JSON text" do
      stub_product_reporting(&(&1 |> put_status(400) |> Req.Test.json(%{})))

      assert_product_unavailable(add(%{sku_id: 42, quantity: 2}))

      assert_received {:product_request, request}
      assert query_pairs(request) == [{"sku_ids", "42"}]
    end
  end

  describe "routes other than add" do
    test "POST /v1/carts and checkout send no request to product" do
      stub_product_reporting(&Req.Test.json(&1, @sku_batch))

      create = post_json("/v1/carts")
      checkout = post_json("/v1/carts/#{Cart.Router.cart_id()}/checkout")

      assert create.status == 201
      assert JSON.decode!(create.resp_body) == %{"id" => Cart.Router.cart_id()}
      assert checkout.status == 202
      assert JSON.decode!(checkout.resp_body) == %{"purchase_id" => Cart.Router.purchase_id()}
      refute_received {:product_request, _}
    end
  end

  test "an unknown path returns 404" do
    conn = conn(:get, "/nope") |> Cart.Router.call(@opts)

    assert conn.status == 404
  end
end
