defmodule Order.FakeConsumerClient do
  @moduledoc """
  Stands in for `BroadwayRabbitMQ.AmqpClient` as the `:inner` client of
  `Order.Consumer.Client`, because `mix test` cannot reach the broker.

  Pass `control: pid` in the options. Each call to `setup_channel/1` sends
  `{:fake_setup_channel, connection}` to that process, and answers with what
  the `:answer` key of the config holds, `{:error, :econnrefused}` unless the
  options set it. A test changes the answer with `set_answer/1`, which takes
  effect for the next `init/1`, as the producer calls `init/1` again before
  each attempt to connect again.
  """

  def init(opts) do
    control = Keyword.fetch!(opts, :control)
    answer = :persistent_term.get({__MODULE__, control}, {:error, :econnrefused})

    {:ok,
     %{
       connection: Keyword.fetch!(opts, :connection),
       control: control,
       answer: answer,
       # The producer sizes its buffer from the prefetch count.
       qos: [prefetch_count: 10]
     }}
  end

  @doc "Sets the answer for the configs that `init/1` builds for `control` from now on."
  def set_answer(control, answer), do: :persistent_term.put({__MODULE__, control}, answer)

  def setup_channel(config) do
    send(config.control, {:fake_setup_channel, config.connection})
    config.answer
  end

  def consume(_channel, _config), do: "fake-tag"
  def close_connection(_config, _channel), do: :ok
end
