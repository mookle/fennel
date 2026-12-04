defmodule Order.Router do
  @moduledoc """
  The HTTP routes of the `order` service.

  `/healthz` is the only route. It sits outside any versioned path and takes
  no auth, so Compose and an operator can probe the service without a token.
  It reports 200 while the database answers and 503 while it does not, since
  `order` can do no work without it.
  """

  use Plug.Router

  plug(:match)
  plug(:dispatch)

  get "/healthz" do
    case Order.Health.check() do
      :ok -> send_json(conn, 200, %{status: "ok"})
      :unavailable -> send_json(conn, 503, %{status: "unavailable"})
    end
  end

  match _ do
    send_resp(conn, 404, "")
  end

  defp send_json(conn, status, body) do
    # JSON defines no charset parameter (RFC 8259), so the header carries none.
    conn
    |> put_resp_content_type("application/json", nil)
    |> send_resp(status, JSON.encode!(body))
  end
end
