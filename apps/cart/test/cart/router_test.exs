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
  @sku_id Enum.at(@sku_batch["items"], 0)["sku_id"]
  @other_sku_id Enum.at(@sku_batch["items"], 1)["sku_id"]
  @missing_id hd(@sku_batch["missing"])

  # The shop_id of each SKU in the SkuBatch example. stub_product_resolves_any/0
  # gives any other id the first item's shop_id.
  @shops Map.new(@sku_batch["items"], &{&1["sku_id"], &1["shop_id"]})
  @template_shop_id hd(@sku_batch["items"])["shop_id"]

  defp shop_of(sku_id), do: Map.get(@shops, sku_id, @template_shop_id)

  # The lines a Cart holds, from a map of sku_id to quantity, each with the
  # shop_id the stubbed product gives.
  defp held(quantities) do
    Map.new(quantities, fn {sku_id, quantity} ->
      {sku_id, %{shop_id: shop_of(sku_id), quantity: quantity}}
    end)
  end

  @token Application.compile_env!(:cart, :product_token)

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

  # Stubs product with a stub that resolves any id it is sent, with the first
  # item of the SkuBatch example under that id.
  defp stub_product_resolves_any do
    [template | _] = @sku_batch["items"]

    stub_product(fn conn ->
      items = for {"sku_ids", id} <- query_pairs(conn), do: Map.put(template, "sku_id", id)
      Req.Test.json(conn, %{"items" => items, "missing" => []})
    end)
  end

  defp query_pairs(conn), do: Enum.to_list(URI.query_decoder(conn.query_string))

  # A user id no other test uses, so the tests can run at the same time.
  defp new_user, do: "user-#{System.unique_integer([:positive])}"

  # A lowercase UUID of its own for each n.
  defp new_sku_id(n) do
    hex = n |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(12, "0")
    "019e0000-0000-7000-8000-" <> hex
  end

  defp items_path(user_id), do: "/v1/users/#{user_id}/cart/items"

  defp post_raw(path, body, content_type \\ "application/json") do
    conn(:post, path, body)
    |> put_req_header("content-type", content_type)
    |> Cart.Router.call(@opts)
  end

  defp post_json(path, body), do: post_raw(path, JSON.encode!(body))

  defp add(user_id, sku_id \\ @sku_id, quantity \\ 2) do
    post_json(items_path(user_id), %{sku_id: sku_id, quantity: quantity})
  end

  defp body(conn), do: JSON.decode!(conn.resp_body)

  defp assert_created(conn, sku_id, quantity) do
    assert conn.status == 201
    assert get_resp_header(conn, "content-type") == ["application/json"]

    assert body(conn) == %{
             "sku_id" => sku_id,
             "shop_id" => shop_of(sku_id),
             "quantity" => quantity
           }
  end

  defp assert_error(conn, status, code) do
    assert conn.status == status
    assert get_resp_header(conn, "content-type") == ["application/json"]
    assert %{"code" => ^code, "message" => message} = body = body(conn)
    assert is_binary(message)
    body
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

  describe "an add whose SKU resolves" do
    setup do
      stub_product_ok()
      :ok
    end

    test "replies 201 with the sku_id and the quantity the cart holds" do
      assert_created(add(new_user(), @sku_id, 2), @sku_id, 2)
    end

    test "creates the cart of a user who has none, holding that one line" do
      user = new_user()
      assert Cart.UserCart.whereis(user) == nil

      add(user, @sku_id, 3)

      assert is_pid(Cart.UserCart.whereis(user))
      assert Cart.UserCart.lines(user) == held(%{@sku_id => 3})
    end

    test "adds the quantity to the line of an SKU the cart already holds, and replies with the sum" do
      user = new_user()

      assert_created(add(user, @sku_id, 2), @sku_id, 2)
      assert_created(add(user, @sku_id, 5), @sku_id, 7)

      assert Cart.UserCart.lines(user) == held(%{@sku_id => 7})
    end

    test "adds a line for a second SKU" do
      user = new_user()

      add(user, @sku_id, 2)
      assert_created(add(user, @other_sku_id, 1), @other_sku_id, 1)

      assert Cart.UserCart.lines(user) == held(%{@sku_id => 2, @other_sku_id => 1})
    end

    test "changes no other user's cart" do
      [first, second] = [new_user(), new_user()]
      add(first, @sku_id, 2)

      assert_created(add(second, @sku_id, 4), @sku_id, 4)
      add(second, @other_sku_id, 1)

      assert Cart.UserCart.lines(first) == held(%{@sku_id => 2})
      assert Cart.UserCart.lines(second) == held(%{@sku_id => 4, @other_sku_id => 1})
      assert Cart.UserCart.whereis(first) != Cart.UserCart.whereis(second)
    end

    test "takes the user_id as the router decodes it, and compares it exactly" do
      n = System.unique_integer([:positive])
      add("user%20#{n}", @sku_id, 2)
      add("User%20#{n}", @sku_id, 5)

      assert Cart.UserCart.lines("user #{n}") == held(%{@sku_id => 2})
      assert Cart.UserCart.lines("User #{n}") == held(%{@sku_id => 5})
    end

    test "stores and replies with the sku_id in lowercase when the request's is in uppercase" do
      user = new_user()

      assert_created(add(user, String.upcase(@sku_id), 2), @sku_id, 2)
      assert_created(add(user, @sku_id, 1), @sku_id, 3)
    end

    test "ignores a field other than sku_id and quantity" do
      conn = post_json(items_path(new_user()), %{sku_id: @sku_id, quantity: 2, note: "x"})

      assert_created(conn, @sku_id, 2)
    end

    test "reads the body as JSON whatever its Content-Type" do
      body = JSON.encode!(%{sku_id: @sku_id, quantity: 2})

      assert_created(post_raw(items_path(new_user()), body, "text/plain"), @sku_id, 2)
    end
  end

  describe "the shop_id of a line" do
    # Stubs product with the SkuBatch example, its first item's shop_id
    # replaced by `shop_id`.
    defp stub_product_shop(shop_id) do
      [first | rest] = @sku_batch["items"]
      batch = %{@sku_batch | "items" => [Map.put(first, "shop_id", shop_id) | rest]}
      stub_product(&Req.Test.json(&1, batch))
    end

    test "is the one product gives for the SKU, and the reply carries it" do
      user = new_user()
      stub_product_shop("shop_x")

      conn = add(user, @sku_id, 2)

      assert conn.status == 201
      assert body(conn) == %{"sku_id" => @sku_id, "shop_id" => "shop_x", "quantity" => 2}
      assert Cart.UserCart.lines(user) == %{@sku_id => %{shop_id: "shop_x", quantity: 2}}
    end

    test "is the one product gave on the latest add of the SKU" do
      user = new_user()
      stub_product_shop("shop_x")
      add(user, @sku_id, 2)

      stub_product_shop("shop_y")
      conn = add(user, @sku_id, 3)

      assert body(conn) == %{"sku_id" => @sku_id, "shop_id" => "shop_y", "quantity" => 5}
      assert Cart.UserCart.lines(user) == %{@sku_id => %{shop_id: "shop_y", quantity: 5}}
    end
  end

  describe "an add whose answer from product is unusable" do
    # Each answer is the SkuBatch example with an entry removed, duplicated or
    # changed. The add asks for the first entry's SKU.
    @first hd(@sku_batch["items"])
    @second Enum.at(@sku_batch["items"], 1)

    @unusable [
      {"a body with no items list", Map.delete(@sku_batch, "items")},
      {"items that are not a list", %{@sku_batch | "items" => @first}},
      {"a body that is not a JSON object", @sku_batch["items"]},
      {"an element of items with no sku_id",
       Map.put(@sku_batch, "items", [@first, Map.delete(@second, "sku_id")])},
      {"an element of items whose sku_id is a number",
       Map.put(@sku_batch, "items", [@first, %{@second | "sku_id" => 42}])},
      {"an element of items that is not an object",
       Map.put(@sku_batch, "items", [@first, @second["sku_id"]])},
      {"the SKU's sku_id twice in items",
       Map.put(@sku_batch, "items", [@first, @second, @first])},
      {"another sku_id twice in items", Map.put(@sku_batch, "items", [@first, @second, @second])},
      {"the SKU's entry with no shop_id",
       Map.put(@sku_batch, "items", [Map.delete(@first, "shop_id"), @second])},
      {"the SKU's entry with a null shop_id",
       Map.put(@sku_batch, "items", [%{@first | "shop_id" => nil}, @second])},
      {"the SKU's entry with a shop_id that is a number",
       Map.put(@sku_batch, "items", [%{@first | "shop_id" => 42}, @second])}
    ]

    for {name, answer} <- @unusable do
      test "replies 502 product_bad_response, and creates no cart, for #{name}" do
        user = new_user()
        stub_product(&Req.Test.json(&1, unquote(Macro.escape(answer))))

        assert_error(add(user, @sku_id, 2), 502, "product_bad_response")
        assert Cart.UserCart.whereis(user) == nil
      end
    end

    test "leaves the cart unchanged" do
      user = new_user()
      stub_product_ok()
      add(user, @sku_id, 2)

      for {name, answer} <- @unusable do
        stub_product(&Req.Test.json(&1, answer))

        assert_error(add(user, @sku_id, 1), 502, "product_bad_response")
        assert Cart.UserCart.lines(user) == held(%{@sku_id => 2}), name
      end
    end

    test "replies product_bad_response, not unknown_sku, for an SKU the answer lacks" do
      stub_product(&Req.Test.json(&1, %{@sku_batch | "items" => [Map.delete(@second, "sku_id")]}))

      assert_error(add(new_user(), @sku_id, 2), 502, "product_bad_response")
    end

    test "ignores the fields of an entry for another SKU" do
      stub_product(
        &Req.Test.json(&1, %{@sku_batch | "items" => [@first, Map.delete(@second, "shop_id")]})
      )

      assert_created(add(new_user(), @sku_id, 2), @sku_id, 2)
    end
  end

  describe "two adds for a user with no cart, at the same time" do
    # The stub holds each request until both have arrived, so both adds reach
    # the cart at the same time, after both resolved their SKU.
    defp stub_product_barrier do
      test = self()

      stub_product(fn conn ->
        send(test, {:arrived, self()})

        receive do
          :go -> Req.Test.json(conn, @sku_batch)
        end
      end)
    end

    defp race(user, adds) do
      stub_product_barrier()

      tasks =
        for {sku_id, quantity} <- adds, do: Task.async(fn -> add(user, sku_id, quantity) end)

      waiting =
        for _ <- adds do
          assert_receive {:arrived, pid}, 1_000
          pid
        end

      Enum.each(waiting, &send(&1, :go))
      Enum.map(tasks, &Task.await/1)
    end

    test "land in one cart" do
      for _ <- 1..20 do
        user = new_user()

        [first, second] = race(user, [{@sku_id, 2}, {@other_sku_id, 3}])

        assert_created(first, @sku_id, 2)
        assert_created(second, @other_sku_id, 3)
        assert Cart.UserCart.lines(user) == held(%{@sku_id => 2, @other_sku_id => 3})
        assert [_] = Registry.lookup(Cart.Registry, user)
      end
    end

    test "of the same SKU, then a third add of it, reply with the sum of all three" do
      for _ <- 1..20 do
        user = new_user()

        replies = race(user, [{@sku_id, 2}, {@sku_id, 3}])

        # The add that lands first replies with its own quantity, and the
        # other with the sum.
        quantities = replies |> Enum.map(&body(&1)["quantity"]) |> Enum.sort()
        assert quantities in [[2, 5], [3, 5]]

        stub_product_ok()
        assert_created(add(user, @sku_id, 4), @sku_id, 9)
      end
    end
  end

  describe "an add whose SKU does not resolve" do
    test "replies 422 unknown_sku for an id product lists in missing" do
      stub_product_ok()

      assert_error(add(new_user(), @missing_id), 422, "unknown_sku")
    end

    test "replies 422 unknown_sku for an id that product's items lack for any other reason" do
      for batch <- [
            %{@sku_batch | "items" => [], "missing" => []},
            # items holds only an SKU other than the one asked for.
            %{@sku_batch | "items" => [hd(@sku_batch["items"])], "missing" => []}
          ] do
        stub_product(&Req.Test.json(&1, batch))

        assert_error(add(new_user(), @other_sku_id), 422, "unknown_sku")
      end
    end

    test "leaves the cart unchanged" do
      user = new_user()
      stub_product_ok()
      add(user, @sku_id, 2)

      add(user, @missing_id, 1)

      assert Cart.UserCart.lines(user) == held(%{@sku_id => 2})
    end
  end

  describe "an add that fails" do
    test "creates no cart, for any reason" do
      failures = [
        {"an invalid body", fn -> stub_product_ok() end, %{sku_id: "nope", quantity: 1}},
        {"a body that is not JSON", fn -> stub_product_ok() end, "{"},
        {"an unknown SKU", fn -> stub_product_ok() end, %{sku_id: @missing_id, quantity: 1}},
        {"a failed call to product",
         fn -> stub_product(&Req.Test.transport_error(&1, :econnrefused)) end,
         %{sku_id: @sku_id, quantity: 1}},
        {"an unusable answer from product",
         fn -> stub_product(&Req.Test.json(&1, Map.delete(@sku_batch, "items"))) end,
         %{sku_id: @sku_id, quantity: 1}}
      ]

      for {reason, stub, request} <- failures do
        user = new_user()
        stub.()

        conn =
          if is_binary(request),
            do: post_raw(items_path(user), request),
            else: post_json(items_path(user), request)

        assert conn.status in [400, 422, 502], reason
        assert Cart.UserCart.whereis(user) == nil, reason
        assert Registry.lookup(Cart.Registry, user) == [], reason
      end
    end
  end

  describe "an add whose body is invalid" do
    setup do
      stub_product_reporting(&Req.Test.json(&1, @sku_batch))
      :ok
    end

    for {name, request, details} <- [
          {"no sku_id", %{quantity: 2}, ["sku_id is required"]},
          {"a sku_id that is not a UUID", %{sku_id: "not-a-uuid", quantity: 2},
           ["sku_id is not a UUID"]},
          {"a sku_id that is not a string", %{sku_id: 42, quantity: 2}, ["sku_id is not a UUID"]},
          {"a null sku_id", %{sku_id: nil, quantity: 2}, ["sku_id is not a UUID"]},
          {"no quantity", %{sku_id: "019df244-fa20-72b6-a1cf-300ff7354d1d"},
           ["quantity is required"]},
          {"a quantity that is not an integer",
           %{sku_id: "019df244-fa20-72b6-a1cf-300ff7354d1d", quantity: "2"},
           ["quantity is not an integer of 1 or more"]},
          {"a quantity that is a fraction",
           %{sku_id: "019df244-fa20-72b6-a1cf-300ff7354d1d", quantity: 1.5},
           ["quantity is not an integer of 1 or more"]},
          {"a quantity of 0", %{sku_id: "019df244-fa20-72b6-a1cf-300ff7354d1d", quantity: 0},
           ["quantity is not an integer of 1 or more"]},
          {"a negative quantity", %{sku_id: "019df244-fa20-72b6-a1cf-300ff7354d1d", quantity: -1},
           ["quantity is not an integer of 1 or more"]},
          {"both fields invalid", %{sku_id: "x", quantity: 0},
           ["sku_id is not a UUID", "quantity is not an integer of 1 or more"]},
          {"an empty object", %{}, ["sku_id is required", "quantity is required"]}
        ] do
      test "replies 400 invalid_request naming each invalid field, for #{name}, and calls no product" do
        conn = post_json(items_path(new_user()), unquote(Macro.escape(request)))

        assert %{"details" => details} = assert_error(conn, 400, "invalid_request")
        assert details == unquote(details)
        refute_received {:product_request, _}
      end
    end

    for {name, body} <- [
          {"a body that is not valid JSON", "{\"sku_id\": "},
          {"an empty body", ""},
          {"a JSON array", "[{\"sku_id\": \"019df244-fa20-72b6-a1cf-300ff7354d1d\"}]"},
          {"a JSON string", "\"019df244-fa20-72b6-a1cf-300ff7354d1d\""},
          {"a JSON number", "2"},
          {"JSON null", "null"}
        ] do
      test "replies 400 invalid_request with a JSON body, for #{name}, and calls no product" do
        conn = post_raw(items_path(new_user()), unquote(body))

        assert_error(conn, 400, "invalid_request")
        refute_received {:product_request, _}
      end
    end

    test "leaves the cart unchanged" do
      user = new_user()
      add(user, @sku_id, 2)

      post_json(items_path(user), %{sku_id: @sku_id, quantity: 0})
      post_raw(items_path(user), "nope")

      assert Cart.UserCart.lines(user) == held(%{@sku_id => 2})
    end
  end

  describe "an add to a cart that holds 100 distinct SKUs" do
    setup do
      stub_product_resolves_any()
      user = new_user()
      held = for n <- 1..100, do: new_sku_id(n)

      for sku_id <- held, do: assert_created(add(user, sku_id, 1), sku_id, 1)

      {:ok, user: user, held: held}
    end

    test "of another SKU replies 422 cart_full, and leaves the cart unchanged", %{
      user: user,
      held: held
    } do
      before = Cart.UserCart.lines(user)
      assert map_size(before) == 100

      assert_error(add(user, new_sku_id(101), 1), 422, "cart_full")

      assert Cart.UserCart.lines(user) == before
      assert Map.keys(before) |> Enum.sort() == Enum.sort(held)
    end

    test "of an SKU the cart already holds still succeeds", %{user: user, held: [sku_id | _]} do
      assert_created(add(user, sku_id, 2), sku_id, 3)
    end
  end

  describe "an add whose call to product fails" do
    defp assert_product_unavailable(conn) do
      assert_error(conn, 502, "product_unavailable")
      refute conn.resp_body =~ @token
    end

    for status <- [400, 401, 403, 404, 500, 503] do
      test "replies 502 product_unavailable when product answers #{status}" do
        stub_product(fn conn ->
          conn
          |> put_status(unquote(status))
          |> Req.Test.json(%{code: "rejected", message: "no"})
        end)

        assert_product_unavailable(add(new_user()))
      end
    end

    test "replies 502 when product keeps answering 500, after the client's retries" do
      stub_product_reporting(&(&1 |> put_status(500) |> Req.Test.json(%{})))

      assert_product_unavailable(add(new_user()))

      # The first attempt and two retries.
      for _ <- 1..3, do: assert_received({:product_request, _})
      refute_received {:product_request, _}
    end

    test "replies 502 within the deadline when product never answers, and creates no cart" do
      user = new_user()
      deadline = Application.fetch_env!(:cart, :product_deadline)
      stub_product(fn _conn -> Process.sleep(:infinity) end)

      {micros, conn} = :timer.tc(fn -> add(user) end)

      assert_product_unavailable(conn)
      assert micros >= deadline * 1_000
      assert micros < (deadline + 500) * 1_000
      assert Cart.UserCart.whereis(user) == nil
    end

    test "does not retry a 400 or a 401" do
      for status <- [400, 401] do
        stub_product_reporting(&(&1 |> put_status(status) |> Req.Test.json(%{})))

        add(new_user())

        assert_received {:product_request, _}
        refute_received {:product_request, _}
      end
    end

    test "replies 502 when no connection to product can be made" do
      stub_product(&Req.Test.transport_error(&1, :econnrefused))

      assert_product_unavailable(add(new_user()))
    end

    test "leaves the cart unchanged" do
      user = new_user()
      stub_product_ok()
      add(user, @sku_id, 2)

      stub_product(&Req.Test.transport_error(&1, :econnrefused))
      add(user, @sku_id, 1)
      add(user, @other_sku_id, 1)

      assert Cart.UserCart.lines(user) == held(%{@sku_id => 2})
    end
  end

  describe "the add's call to product" do
    test "sends GET <url>/skus:batchGet with one sku_ids parameter, the request's sku_id" do
      stub_product_reporting(&Req.Test.json(&1, @sku_batch))

      add(new_user())

      assert_received {:product_request, request}
      assert request.method == "GET"
      assert request.host == "product.test"
      assert request.request_path == "/v1/skus:batchGet"
      assert query_pairs(request) == [{"sku_ids", @sku_id}]
      refute_received {:product_request, _}
    end

    test "sends Authorization: Bearer <configured token>" do
      stub_product_reporting(&Req.Test.json(&1, @sku_batch))

      add(new_user())

      assert_received {:product_request, request}
      assert get_req_header(request, "authorization") == ["Bearer #{@token}"]
    end

    test "is made on every add, one id at a time" do
      stub_product_reporting(&Req.Test.json(&1, @sku_batch))
      user = new_user()

      add(user, @sku_id)
      add(user, @other_sku_id)
      add(user, @sku_id)

      for sku_id <- [@sku_id, @other_sku_id, @sku_id] do
        assert_received {:product_request, request}
        assert query_pairs(request) == [{"sku_ids", sku_id}]
      end

      refute_received {:product_request, _}
    end
  end

  describe "a cart whose process exits abnormally" do
    setup do
      stub_product_ok()
      :ok
    end

    test "is gone, no other cart changes, and the next add creates a new cart with only the new line" do
      [user, other] = [new_user(), new_user()]
      add(user, @sku_id, 2)
      add(user, @other_sku_id, 1)
      add(other, @sku_id, 4)

      pid = Cart.UserCart.whereis(user)
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^ref, :process, ^pid, :killed}

      assert Cart.UserCart.lines(user) == nil
      assert Cart.UserCart.lines(other) == held(%{@sku_id => 4})

      assert_created(add(user, @other_sku_id, 3), @other_sku_id, 3)
      assert Cart.UserCart.lines(user) == held(%{@other_sku_id => 3})
      assert Cart.UserCart.whereis(user) != pid
      assert Cart.UserCart.lines(other) == held(%{@sku_id => 4})
    end

    test "is not restarted" do
      user = new_user()
      add(user, @sku_id, 2)
      pid = Cart.UserCart.whereis(user)
      ref = Process.monitor(pid)

      Process.exit(pid, :boom)
      assert_receive {:DOWN, ^ref, :process, ^pid, :boom}

      Process.sleep(20)
      assert Cart.UserCart.whereis(user) == nil
    end
  end

  describe "the routes that took a cart id" do
    test "reply 404" do
      stub_product_reporting(&Req.Test.json(&1, @sku_batch))
      cart_id = "019e8a3c-5d20-7a41-9c3e-2b7f1d6e4a80"

      for path <- ["/v1/carts", "/v1/carts/#{cart_id}/items", "/v1/carts/#{cart_id}/checkout"] do
        conn = post_json(path, %{sku_id: @sku_id, quantity: 2})
        assert conn.status == 404, path
      end

      refute_received {:product_request, _}
    end
  end

  describe "the add's replies" do
    test "equal the examples in contracts/cart.openapi.yaml" do
      user = new_user()
      %{"sku_id" => sku_id} = Cart.CartContract.example!("CartItemAdd")
      stub_product_resolves_any()
      add(user, sku_id, 3)

      assert body(post_json(items_path(user), Cart.CartContract.example!("CartItemAdd"))) ==
               Cart.CartContract.example!("CartItemAdded")

      assert body(post_json(items_path(new_user()), %{sku_id: "x", quantity: 0})) ==
               Cart.CartContract.example!("InvalidItem")

      assert body(post_raw(items_path(new_user()), "[]")) == Cart.CartContract.example!("NotJson")

      stub_product_ok()

      assert body(add(new_user(), @missing_id)) == Cart.CartContract.example!("UnknownSku")

      stub_product(&Req.Test.transport_error(&1, :econnrefused))

      assert body(add(new_user())) == Cart.CartContract.example!("ProductUnavailable")

      stub_product(&Req.Test.json(&1, Map.delete(@sku_batch, "items")))

      assert body(add(new_user())) == Cart.CartContract.example!("ProductBadResponse")

      stub_product_resolves_any()
      full = new_user()
      for n <- 1..100, do: add(full, new_sku_id(n), 1)

      assert body(add(full, new_sku_id(101), 1)) == Cart.CartContract.example!("CartFull")
    end
  end

  test "an add with an empty user_id segment replies 404" do
    stub_product_ok()

    conn = post_json("/v1/users//cart/items", %{sku_id: @sku_id, quantity: 2})

    assert conn.status == 404
  end

  test "an unknown path returns 404" do
    conn = conn(:get, "/nope") |> Cart.Router.call(@opts)

    assert conn.status == 404
  end
end
