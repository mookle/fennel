defmodule Order.EventContract do
  @moduledoc """
  Reads the `data` schemas in `contracts/events.md`, so the tests validate an
  event against the contract and nothing transcribes the schema (ADR-0015).
  """

  @path Path.expand("../../../../contracts/events.md", __DIR__)

  @doc """
  The JSON Schema in the fenced `json` block under `#### \\`data\\` schema` in
  the section `### \\`<event>\\``, decoded.
  """
  def data_schema!(event) do
    lines = @path |> File.read!() |> String.split("\n")

    lines
    |> Enum.drop_while(&(&1 != "### `#{event}`"))
    |> drop_heading!("### `#{event}`", event)
    |> Enum.take_while(&(not String.starts_with?(&1, "### ")))
    |> Enum.drop_while(&(&1 != "#### `data` schema"))
    |> drop_heading!("#### `data` schema", event)
    |> Enum.drop_while(&(&1 != "```json"))
    |> drop_heading!("```json", event)
    |> Enum.take_while(&(&1 != "```"))
    |> Enum.join("\n")
    |> JSON.decode!()
  end

  defp drop_heading!([heading | rest], heading, _event), do: rest

  defp drop_heading!(_lines, heading, event) do
    raise ArgumentError, "#{@path} has no line #{inspect(heading)} for the event #{event}"
  end
end
