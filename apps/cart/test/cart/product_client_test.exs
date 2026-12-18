defmodule Cart.ProductClientTest do
  use ExUnit.Case, async: true

  import ExUnit.CaptureLog
  import Plug.Conn

  @sku_batch Cart.ProductContract.example!("SkuBatch")
  @sku_id "0190a1b2-c3d4-7e5f-8a6b-7c8d9e0f1a2b"
  @token Application.compile_env!(:cart, :product_token)

  defp stub_product(fun), do: Req.Test.stub(Cart.ProductClient, fun)

  # The lines cart logs for failed calls. Req also logs each retry, which is
  # not cart's line.
  defp failure_lines(log) do
    log |> String.split("\n") |> Enum.filter(&(&1 =~ "product batchGet failed"))
  end

  test "returns the decoded body when product answers 200" do
    stub_product(&Req.Test.json(&1, @sku_batch))

    assert Cart.ProductClient.batch_get([@sku_id]) == {:ok, @sku_batch}
  end

  test "logs nothing when product answers 200" do
    stub_product(&Req.Test.json(&1, @sku_batch))

    log = capture_log(fn -> Cart.ProductClient.batch_get([@sku_id]) end)

    assert failure_lines(log) == []
  end

  for status <- [400, 401, 500] do
    test "logs a #{status} once, at warning level, with the status and without the token" do
      stub_product(&(&1 |> put_status(unquote(status)) |> Req.Test.json(%{})))

      log =
        capture_log([level: :warning], fn ->
          assert Cart.ProductClient.batch_get([@sku_id]) ==
                   {:error, {:status, unquote(status)}}
        end)

      assert [line] = failure_lines(log)
      assert line =~ "[warning]"
      assert line =~ "status #{unquote(status)}"
      refute log =~ @token
    end
  end

  test "logs a transport error once, at warning level, with the error and without the token" do
    stub_product(&Req.Test.transport_error(&1, :econnrefused))

    log =
      capture_log([level: :warning], fn ->
        assert {:error, %Req.TransportError{reason: :econnrefused}} =
                 Cart.ProductClient.batch_get([@sku_id])
      end)

    assert [line] = failure_lines(log)
    assert line =~ "[warning]"
    assert line =~ "connection refused"
    refute log =~ @token
  end

  test "a call whose task exits fails, and logs once without the token" do
    stub_product(fn _conn -> exit(:boom) end)

    log =
      capture_log([level: :warning], fn ->
        assert {:error, {:exit, _reason}} = Cart.ProductClient.batch_get([@sku_id])
      end)

    assert [_line] = Enum.filter(failure_lines(log), &(&1 =~ "the call exited"))
    refute log =~ @token
  end
end
