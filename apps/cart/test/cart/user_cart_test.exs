defmodule Cart.UserCartTest do
  use ExUnit.Case, async: true

  alias Cart.UserCart

  @sku_id "019df244-fa20-72b6-a1cf-300ff7354d1d"
  @shop_id "shop_42"

  defp line(quantity), do: %{shop_id: @shop_id, quantity: quantity}

  defp item(sku_id, quantity), do: %{sku_id: sku_id, shop_id: @shop_id, quantity: quantity}

  defp new_user, do: "user-#{System.unique_integer([:positive])}"

  defp sku_id(n) do
    hex = n |> Integer.to_string(16) |> String.downcase() |> String.pad_leading(12, "0")
    "019e0000-0000-7000-8000-" <> hex
  end

  test "the first add starts the process under the user_id, holding that one line" do
    user = new_user()

    assert UserCart.add(user, @sku_id, @shop_id, 2) == {:ok, item(@sku_id, 2)}

    assert [{pid, _}] = Registry.lookup(Cart.Registry, user)
    assert UserCart.whereis(user) == pid
    assert UserCart.lines(user) == %{@sku_id => line(2)}

    assert [{:undefined, ^pid, :worker, [UserCart]}] =
             DynamicSupervisor.which_children(Cart.UserCartSupervisor)
             |> Enum.filter(fn {_, child, _, _} -> child == pid end)
  end

  test "a line holds its shop_id, and an add of an SKU the cart holds sums the quantity and takes the new shop_id" do
    user = new_user()

    assert UserCart.add(user, @sku_id, "shop_a", 2) ==
             {:ok, %{sku_id: @sku_id, shop_id: "shop_a", quantity: 2}}

    assert UserCart.add(user, sku_id(1), "shop_b", 1) ==
             {:ok, %{sku_id: sku_id(1), shop_id: "shop_b", quantity: 1}}

    assert UserCart.add(user, @sku_id, "shop_c", 3) ==
             {:ok, %{sku_id: @sku_id, shop_id: "shop_c", quantity: 5}}

    assert UserCart.lines(user) == %{
             @sku_id => %{shop_id: "shop_c", quantity: 5},
             sku_id(1) => %{shop_id: "shop_b", quantity: 1}
           }
  end

  test "a user with no cart has no process and no lines" do
    user = new_user()

    assert UserCart.whereis(user) == nil
    assert UserCart.lines(user) == nil
  end

  test "many adds at the same time for a user with no cart land in one process" do
    user = new_user()

    results =
      1..50
      |> Enum.map(fn _ -> Task.async(fn -> UserCart.add(user, @sku_id, @shop_id, 1) end) end)
      |> Enum.map(&Task.await/1)

    assert results |> Enum.map(fn {:ok, %{quantity: total}} -> total end) |> Enum.sort() ==
             Enum.to_list(1..50)

    assert UserCart.lines(user) == %{@sku_id => line(50)}
    assert [_] = Registry.lookup(Cart.Registry, user)
  end

  test "holds max_lines distinct SKUs, and refuses another" do
    user = new_user()
    assert UserCart.max_lines() == 100

    for n <- 1..100,
        do: assert(UserCart.add(user, sku_id(n), @shop_id, 1) == {:ok, item(sku_id(n), 1)})

    assert UserCart.add(user, sku_id(101), @shop_id, 1) == {:error, :cart_full}
    assert map_size(UserCart.lines(user)) == 100
    refute Map.has_key?(UserCart.lines(user), sku_id(101))
    assert UserCart.add(user, sku_id(100), @shop_id, 4) == {:ok, item(sku_id(100), 5)}
  end

  test "an add right after the process exits starts a new cart" do
    user = new_user()
    UserCart.add(user, @sku_id, @shop_id, 2)
    pid = UserCart.whereis(user)

    # No wait for the Registry to drop the name, so the add may still find the
    # process that exited.
    Process.exit(pid, :kill)

    assert UserCart.add(user, sku_id(1), @shop_id, 3) == {:ok, item(sku_id(1), 3)}
    assert UserCart.lines(user) == %{sku_id(1) => line(3)}
  end
end
