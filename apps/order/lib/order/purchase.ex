defmodule Order.Purchase do
  @moduledoc """
  The `data` of a valid `purchase.submitted`: the Purchase that `order`
  splits into one Order per shop.

  `from_data/1` checks the data with Ecto changesets, and returns the Purchase
  or the reason the data is not valid. The data is valid when all of these
  hold, and the checks run in this order:

    1. Every field the `purchase.submitted` data schema in
       `contracts/events.md` requires is present, not null, and of its type.
       An optional field may be absent, and when present it is not null and
       is of its type. Unknown keys are ignored.
    2. `lines` holds at least one entry, and each `quantity` is at least 1.
    3. `purchase_id` and each `sku_id`, in `lines` and in `shipping.lines`,
       is a lowercase UUID. `user_id` and `shop_id` are any string
       (ADR-0024).
    4. `unit_price`, `shipping.total` and each shipping `cost` are unsigned
       decimals with exactly four places that fit `NUMERIC(15,4)` (ADR-0017).
    5. `currency` and `shipping.currency` are three capital letters, and each
       line's `currency` is `shipping.currency`, so one currency covers both
       amounts of an OrderSku.
    6. No `sku_id` appears twice in `lines`, and `shipping.lines` holds
       exactly one entry for each `sku_id` of `lines` and no other.

  The checks of one object run before the checks of the objects it holds,
  and the checks across fields, 5 and 6, run once every field passes. The
  reason names the first check that fails, with the path of its field.
  """

  use Ecto.Schema

  import Ecto.Changeset

  alias Ecto.Changeset

  @uuid ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/
  @amount ~r/\A[0-9]{1,11}\.[0-9]{4}\z/
  @currency ~r/\A[A-Z]{3}\z/

  @not_uuid "is not a lowercase UUID"
  @not_amount "is not a decimal string with four places that fits NUMERIC(15,4)"
  @not_currency "is not three capital letters"

  defmodule JSONInteger do
    @moduledoc false
    # A JSON integer, and nothing else. Ecto's :integer would cast the string
    # "1" to 1, and the contract's quantity is a JSON integer.
    use Ecto.Type

    def type, do: :integer
    def cast(value) when is_integer(value), do: {:ok, value}
    def cast(_value), do: :error
    def load(value), do: {:ok, value}
    def dump(value), do: {:ok, value}
  end

  defmodule Address do
    @moduledoc "The `delivery_address` of a Purchase."
    use Ecto.Schema

    @primary_key false
    embedded_schema do
      field(:name, :string)
      field(:line1, :string)
      field(:line2, :string)
      field(:city, :string)
      field(:postcode, :string)
      field(:country_id, :string)
      field(:region_id, :string)
    end
  end

  defmodule ShippingLine do
    @moduledoc "The shipping cost of one SKU of a Purchase."
    use Ecto.Schema

    @primary_key false
    embedded_schema do
      field(:sku_id, :string)
      field(:cost, :string)
    end
  end

  defmodule Shipping do
    @moduledoc "The `shipping` of a Purchase."
    use Ecto.Schema

    @primary_key false
    embedded_schema do
      field(:currency, :string)
      field(:total, :string)
      embeds_many(:lines, ShippingLine)
    end
  end

  defmodule Line do
    @moduledoc "One line of a Purchase, as `cart` crystallised it (ADR-0004)."
    use Ecto.Schema

    @primary_key false
    embedded_schema do
      field(:sku_id, :string)
      field(:shop_id, :string)
      field(:sku_code, :string)
      field(:name, :string)
      field(:description, :string)
      field(:unit_price, :string)
      field(:currency, :string)
      field(:quantity, Order.Purchase.JSONInteger)
    end
  end

  @primary_key false
  embedded_schema do
    field(:purchase_id, :string)
    field(:user_id, :string)
    embeds_one(:delivery_address, Address)
    embeds_one(:shipping, Shipping)
    embeds_many(:lines, Line)
  end

  @type t :: %__MODULE__{}

  @doc """
  Reads the `data` of a `purchase.submitted` as a Purchase. Returns
  `{:error, reason}` when the data is not valid, where the reason names the
  first check that fails. See the moduledoc for the checks.
  """
  @spec from_data(map()) :: {:ok, t()} | {:error, String.t()}
  def from_data(%{} = data) do
    changeset = changeset(data)

    if changeset.valid? do
      {:ok, apply_changes(changeset)}
    else
      {:error, first_error(changeset, "data") || "data is not valid"}
    end
  end

  @doc """
  The `delivery_address` of `purchase` as a map, with the keys the Purchase
  carried and no other.
  """
  @spec delivery_address(t()) :: %{atom() => String.t()}
  def delivery_address(%__MODULE__{delivery_address: address}) do
    address |> Map.from_struct() |> Map.reject(fn {_key, value} -> value == nil end)
  end

  defp changeset(params) do
    %__MODULE__{}
    |> cast_fields(params, [:purchase_id, :user_id], [])
    |> check_keys(params, [:delivery_address, :shipping, :lines], [])
    |> cast_embed(:delivery_address, with: &address/2)
    |> cast_embed(:shipping, with: &shipping/2)
    |> cast_list(params, :lines, &line/2)
    |> not_empty(params, :lines)
    |> validate_format(:purchase_id, @uuid, message: @not_uuid)
    |> across_fields()
  end

  defp address(address, params) do
    cast_fields(address, params, [:line1, :city, :country_id], [
      :name,
      :line2,
      :postcode,
      :region_id
    ])
  end

  defp shipping(shipping, params) do
    shipping
    |> cast_fields(params, [:currency, :total], [])
    |> check_keys(params, [:lines], [])
    |> cast_list(params, :lines, &shipping_line/2)
    |> validate_format(:currency, @currency, message: @not_currency)
    |> validate_format(:total, @amount, message: @not_amount)
  end

  defp shipping_line(line, params) do
    line
    |> cast_fields(params, [:sku_id, :cost], [])
    |> validate_format(:sku_id, @uuid, message: @not_uuid)
    |> validate_format(:cost, @amount, message: @not_amount)
  end

  defp line(line, params) do
    line
    |> cast_fields(
      params,
      [:sku_id, :shop_id, :sku_code, :name, :unit_price, :currency, :quantity],
      [:description]
    )
    |> validate_number(:quantity, greater_than_or_equal_to: 1, message: "is less than 1")
    |> validate_format(:sku_id, @uuid, message: @not_uuid)
    |> validate_format(:unit_price, @amount, message: @not_amount)
    |> validate_format(:currency, @currency, message: @not_currency)
  end

  # Casts the fields as they are, so an empty string stays a string, and
  # checks that each required field is present and that no field is null.
  defp cast_fields(struct_or_changeset, params, required, optional) do
    struct_or_changeset
    |> cast(params, required ++ optional, empty_values: [])
    |> check_keys(params, required, optional)
  end

  defp check_keys(changeset, params, required, optional) do
    Enum.reduce(required ++ optional, changeset, fn field, changeset ->
      case Map.fetch(params, Atom.to_string(field)) do
        {:ok, nil} ->
          add_error(changeset, field, "is null")

        {:ok, _value} ->
          changeset

        :error ->
          if field in required, do: add_error(changeset, field, "is missing"), else: changeset
      end
    end)
  end

  # Casts a list of objects. cast_embed alone also takes an object whose keys
  # are indexes, as Ecto does for form params, and the contract types each
  # list as a JSON array.
  defp cast_list(changeset, params, field, with) do
    case Map.fetch(params, Atom.to_string(field)) do
      {:ok, %{}} -> add_error(changeset, field, "is not a list of objects")
      _other -> cast_embed(changeset, field, with: with)
    end
  end

  defp not_empty(changeset, params, field) do
    case Map.fetch(params, Atom.to_string(field)) do
      {:ok, []} -> add_error(changeset, field, "is empty")
      _other -> changeset
    end
  end

  # Checks 5 and 6, once every field has passed its own checks.
  defp across_fields(%Changeset{valid?: false} = changeset), do: changeset

  defp across_fields(changeset) do
    %{shipping: shipping, lines: lines} = apply_changes(changeset)
    line_ids = Enum.map(lines, & &1.sku_id)
    shipping_ids = Enum.map(shipping.lines, & &1.sku_id)

    cond do
      line = Enum.find(lines, &(&1.currency != shipping.currency)) ->
        add_error(
          changeset,
          :lines,
          "hold the currency #{line.currency} for the sku_id #{line.sku_id}, " <>
            "which is not shipping.currency #{shipping.currency}"
        )

      id = repeated(line_ids) ->
        add_error(changeset, :lines, "hold the sku_id #{id} more than once")

      id = repeated(shipping_ids) ->
        add_error(changeset, :shipping, "lines hold the sku_id #{id} more than once")

      id = Enum.find(line_ids, &(&1 not in shipping_ids)) ->
        add_error(changeset, :shipping, "lines hold no entry for the sku_id #{id} of lines")

      id = Enum.find(shipping_ids, &(&1 not in line_ids)) ->
        add_error(changeset, :shipping, "lines hold the sku_id #{id}, which lines do not")

      true ->
        changeset
    end
  end

  # The first id that appears again later in ids.
  defp repeated([]), do: nil
  defp repeated([id | rest]), do: if(id in rest, do: id, else: repeated(rest))

  # The first error of a changeset, its own before those of the objects it
  # holds, each in the order its check ran, as "<path> <message>".
  defp first_error(%Changeset{} = changeset, path) do
    case Enum.reverse(changeset.errors) do
      [{field, {message, opts}} | _] ->
        "#{path}.#{field} #{message(message, opts)}"

      [] ->
        Enum.find_value(changeset.data.__struct__.__schema__(:embeds), fn field ->
          nested_error(Map.get(changeset.changes, field), "#{path}.#{field}")
        end)
    end
  end

  defp nested_error(%Changeset{valid?: false} = changeset, path),
    do: first_error(changeset, path)

  defp nested_error(changesets, path) when is_list(changesets) do
    changesets
    |> Enum.with_index()
    |> Enum.find_value(fn {changeset, index} -> nested_error(changeset, "#{path}[#{index}]") end)
  end

  defp nested_error(_change, _path), do: nil

  # A failed cast names the type the field wants.
  defp message(message, opts) do
    if opts[:validation] in [:cast, :embed] and Keyword.has_key?(opts, :type) do
      "is not #{type_name(opts[:type])}"
    else
      message
    end
  end

  defp type_name(:string), do: "a string"
  defp type_name(Order.Purchase.JSONInteger), do: "an integer"
  defp type_name(:map), do: "an object"
  defp type_name({:array, :map}), do: "a list of objects"
  defp type_name(type), do: inspect(type)
end
