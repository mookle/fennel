defmodule Order.Consumer.Lifeline do
  @moduledoc """
  A process that runs for as long as `order` is not shutting down, so that
  `Order.Consumer` can learn when it is.

  A wait for the database runs inside `Order.Consumer.handle_message/3`, and
  blocks the processor, so Broadway's drain on shutdown would wait for it.
  The wait monitors this process instead, and ends at once when it stops.
  `Order.Application` starts it as its last child, so on SIGTERM the
  supervisor stops it before any other, the pipeline included. While it is
  not running, a database failure starts no wait.

  It holds no state and does no work.

  ## Options

    * `:name` - the name it registers under, `Order.Consumer.Lifeline` by
      default.
  """

  use Agent

  @doc "Starts the process. See the moduledoc for the options."
  def start_link(opts \\ []) do
    Agent.start_link(fn -> nil end, name: Keyword.get(opts, :name, __MODULE__))
  end
end
