defmodule Cart.ProductClientDeadlineTest do
  # Each test waits out the deadline, and reads the log that the whole node
  # writes meanwhile, so the tests run alone, after the async ones.
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Plug.Conn

  @sku_batch Cart.ProductContract.example!("SkuBatch")
  @sku_id "0190a1b2-c3d4-7e5f-8a6b-7c8d9e0f1a2b"
  @token Application.compile_env!(:cart, :product_token)

  setup do
    {:ok, deadline: Application.fetch_env!(:cart, :product_deadline)}
  end

  defp stub_product(fun), do: Req.Test.stub(Cart.ProductClient, fun)

  defp failure_lines(log) do
    log |> String.split("\n") |> Enum.filter(&(&1 =~ "product batchGet failed"))
  end

  defp timed(fun) do
    {micros, result} = :timer.tc(fun)
    {div(micros, 1_000), result}
  end

  test "ends a call that has no answer by the deadline, and logs it once without the token", %{
    deadline: deadline
  } do
    stub_product(fn _conn -> Process.sleep(:infinity) end)

    log =
      capture_log([level: :warning], fn ->
        {millis, result} = timed(fn -> Cart.ProductClient.batch_get([@sku_id]) end)

        assert result == {:error, :deadline}
        assert millis >= deadline
        assert millis < deadline + 500
      end)

    assert [line] = failure_lines(log)
    assert line =~ "[warning]"
    assert line =~ "no answer within #{deadline} ms"
    refute log =~ @token
  end

  test "counts every attempt, retry and wait toward the deadline", %{deadline: deadline} do
    # Each attempt alone ends well inside the deadline, and the three that
    # the client makes do not.
    test = self()

    stub_product(fn conn ->
      send(test, :attempt)
      Process.sleep(div(deadline * 2, 5))
      conn |> put_status(500) |> Req.Test.json(%{})
    end)

    {millis, _log} =
      timed(fn ->
        capture_log(fn -> send(test, {:result, Cart.ProductClient.batch_get([@sku_id])}) end)
      end)

    assert_received {:result, {:error, :deadline}}
    assert millis < deadline + 500
    for _ <- 1..3, do: assert_received(:attempt)
    refute_received :attempt
  end

  test "lets a call that answers within the deadline succeed" do
    stub_product(fn conn ->
      Process.sleep(50)
      Req.Test.json(conn, @sku_batch)
    end)

    assert Cart.ProductClient.batch_get([@sku_id]) == {:ok, @sku_batch}
  end
end
