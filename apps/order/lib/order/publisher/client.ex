defmodule Order.Publisher.Client do
  @moduledoc """
  The calls `Order.Publisher` makes to an AMQP broker.

  `Order.Publisher.AMQPClient` makes them to RabbitMQ with the `amqp` package.
  The tests put a stand-in in its place, because `mix test` cannot reach the
  broker.

  A handle is whatever `connect/2` returns. `Order.Publisher` holds it and
  passes it back, and never looks inside it.
  """

  @type handle :: term()

  @doc """
  Opens a connection to `url` and a channel in confirm mode on it.

  `arg` is the second element of the `{module, arg}` pair that
  `Order.Publisher` takes as its `:client` option.
  """
  @callback connect(url :: String.t(), arg :: term()) :: {:ok, handle()} | {:error, term()}

  @doc "The processes whose exit means the connection or the channel is gone."
  @callback watch(handle()) :: [pid()]

  @doc "Publishes `payload` to `exchange` with `routing_key` and the message `properties`."
  @callback publish(
              handle(),
              exchange :: String.t(),
              routing_key :: String.t(),
              payload :: binary(),
              properties :: keyword()
            ) :: :ok | {:error, term()}

  @doc """
  Waits up to `timeout` milliseconds for the broker to confirm every message
  published since the last wait. Returns `true` when the broker acked them all,
  `false` when it nacked any, and `:timeout` when the time ran out.
  """
  @callback wait_for_confirms(handle(), timeout :: non_neg_integer()) :: boolean() | :timeout

  @doc "Closes the connection, if it is still open."
  @callback close(handle()) :: :ok
end
