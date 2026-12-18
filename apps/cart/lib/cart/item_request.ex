defmodule Cart.ItemRequest do
  @moduledoc """
  Reads and validates the body of an add, `POST /v1/users/{user_id}/cart/items`.

  The body must be a JSON object with a `sku_id` that is a UUID string and a
  `quantity` that is an integer of 1 or more. Any other field is ignored. The
  body is read as JSON whatever its `Content-Type`.
  """

  @uuid ~r/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/i

  @type t :: %{sku_id: String.t(), quantity: pos_integer()}

  @doc """
  Parses `body`, the raw request body.

  Returns `{:ok, item}`, with the `sku_id` in lowercase. Returns
  `{:error, :not_json}` when `body` is not a JSON object, and
  `{:error, {:invalid, details}}` when it is one, with one line of `details`
  for each invalid field.
  """
  @spec parse(binary()) :: {:ok, t()} | {:error, :not_json | {:invalid, [String.t()]}}
  def parse(body) when is_binary(body) do
    case JSON.decode(body) do
      {:ok, %{} = params} -> validate(params)
      _ -> {:error, :not_json}
    end
  end

  defp validate(params) do
    case {sku_id(params), quantity(params)} do
      {{:ok, sku_id}, {:ok, quantity}} ->
        {:ok, %{sku_id: sku_id, quantity: quantity}}

      fields ->
        details = for {:error, detail} <- Tuple.to_list(fields), do: detail
        {:error, {:invalid, details}}
    end
  end

  defp sku_id(%{"sku_id" => sku_id}) when is_binary(sku_id) do
    # A UUID's hex digits may come in either case (RFC 9562). product answers
    # in lowercase (ADR-0024), so cart stores and compares the lowercase form.
    if sku_id =~ @uuid,
      do: {:ok, String.downcase(sku_id)},
      else: {:error, "sku_id is not a UUID"}
  end

  defp sku_id(%{"sku_id" => _}), do: {:error, "sku_id is not a UUID"}
  defp sku_id(_), do: {:error, "sku_id is required"}

  defp quantity(%{"quantity" => q}) when is_integer(q) and q >= 1, do: {:ok, q}
  defp quantity(%{"quantity" => _}), do: {:error, "quantity is not an integer of 1 or more"}
  defp quantity(_), do: {:error, "quantity is required"}
end
