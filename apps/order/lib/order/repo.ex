defmodule Order.Repo do
  @moduledoc """
  The repo on the `order` database, which no other service reads (ADR-0002).
  """

  use Ecto.Repo, otp_app: :order, adapter: Ecto.Adapters.Postgres
end
