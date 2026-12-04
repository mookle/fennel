defmodule Order.RouterTest do
  use ExUnit.Case, async: true

  import Plug.Test
  import Plug.Conn

  @opts Order.Router.init([])

  # /healthz queries order-db, so this test needs it.
  setup do
    :ok = Ecto.Adapters.SQL.Sandbox.checkout(Order.Repo)
  end

  test "GET /healthz returns 200 with a JSON status while the database answers" do
    conn = conn(:get, "/healthz") |> Order.Router.call(@opts)

    assert conn.status == 200
    assert get_resp_header(conn, "content-type") == ["application/json"]
    assert JSON.decode!(conn.resp_body) == %{"status" => "ok"}
  end

  test "GET /healthz needs no Authorization header" do
    conn = conn(:get, "/healthz") |> Order.Router.call(@opts)

    assert get_req_header(conn, "authorization") == []
    assert conn.status == 200
  end

  test "any other path returns 404" do
    for path <- ["/", "/v1/healthz", "/v1/orders"] do
      conn = conn(:get, path) |> Order.Router.call(@opts)
      assert conn.status == 404, "#{path} returned #{conn.status}"
    end
  end
end
