defmodule Order.Consumer do
  @moduledoc """
  The Broadway pipeline that consumes `purchase.submitted` from the queue
  `order.purchase.submitted`.

  For each valid message, it logs the message once at info level, has
  `Order.Accepted` publish `order.accepted`, and acks the message once the
  broker has confirmed every message that publishes. When the publish fails,
  it rejects the message with a requeue, so the broker delivers it again. A
  message the queue delivers more than 20 times is dead-lettered (task 012).

  A valid message is a JSON envelope with `type` `purchase.submitted` and a
  string `data.purchase_id`. The pipeline logs any other message once at
  warning level, publishes nothing, and rejects it without requeue, so the
  broker dead-letters it to `order.purchase.submitted.dead-letter`.

  The pipeline neither declares nor binds anything on the broker; the broker
  loads the queue from its definitions (ADR-0034). It connects in the
  background through `Order.Consumer.Client`, so `order` starts and serves
  while the broker is down, and it connects again after a lost connection.

  ## Options

    * `:name` - the pipeline's name, `Order.Consumer` by default.
    * `:publisher` - the `Order.Publisher` it publishes through,
      `Order.Publisher` by default.
    * `:producer` - the Broadway producer, as `{module, options}`. By default
      the `broadway_rabbitmq` producer with `producer_options/0`. The tests
      set `Broadway.DummyProducer`.
  """

  use Broadway

  require Logger

  alias Broadway.Message

  @queue "order.purchase.submitted"

  # The longest a message body may be in a log line.
  @excerpt_bytes 200

  @doc "Starts the pipeline. See the moduledoc for the options."
  def start_link(opts \\ []) do
    producer =
      Keyword.get_lazy(opts, :producer, fn ->
        {BroadwayRabbitMQ.Producer, producer_options()}
      end)

    Broadway.start_link(__MODULE__,
      name: Keyword.get(opts, :name, __MODULE__),
      # One producer holds one consumer on the queue.
      producer: [module: producer, concurrency: 1],
      # Order.Publisher publishes one request at a time, so more processors
      # would only wait for it. Each takes one message at a time, so each
      # message is acked as soon as its own publish is confirmed.
      processors: [default: [concurrency: 1, max_demand: 1]],
      context: %{publisher: Keyword.get(opts, :publisher, Order.Publisher)}
    )
  end

  @doc """
  The options of the `broadway_rabbitmq` producer.

  A message that succeeds is acked, and a failed message is rejected with a
  requeue unless `handle_message/3` says otherwise. The URL comes from the
  `:amqp_url` application config, through `Order.Consumer.Client`, and never
  sits in the options.
  """
  def producer_options do
    [
      queue: @queue,
      # Order.Consumer.Client puts the URL in place when it connects.
      connection: [],
      name: "order consumer",
      client: Order.Consumer.Client,
      url: &amqp_url/0,
      on_success: :ack,
      on_failure: :reject_and_requeue,
      qos: [prefetch_count: 10],
      # The wait before each attempt to connect again grows from 1 to 5
      # seconds while the broker stays down.
      backoff_type: :rand_exp,
      backoff_min: 1_000,
      backoff_max: 5_000
    ]
  end

  @doc false
  def amqp_url, do: Application.get_env(:order, :amqp_url)

  @impl true
  def handle_message(_processor, %Message{} = message, %{publisher: publisher}) do
    case purchase_submitted(message.data) do
      {:ok, event} ->
        purchase_id = event.data["purchase_id"]

        Logger.info("consumed id=#{show(event.id)} type=#{event.type} purchase_id=#{purchase_id}")

        case Order.Accepted.publish(publisher, purchase_id) do
          :ok ->
            message

          # Order.Publisher has logged the failure. The message goes back to
          # the queue.
          {:error, reason} ->
            Message.failed(message, {:publish_failed, reason})
        end

      {:error, reason} ->
        Logger.warning(
          "rejected a message that is not a valid purchase.submitted, " <>
            "so the broker dead-letters it: #{reason}; body: #{excerpt(message.data)}"
        )

        message
        |> Message.configure_ack(on_failure: :reject)
        |> Message.failed(reason)
    end
  end

  @doc """
  Reads a message body as a valid `purchase.submitted`: a JSON envelope with
  `type` `purchase.submitted` and a string `data.purchase_id`. Returns
  `{:error, reason}` for any other body.
  """
  @spec purchase_submitted(binary()) :: {:ok, Order.Event.t()} | {:error, String.t()}
  def purchase_submitted(body) do
    with {:ok, event} <- Order.Event.decode(body),
         :ok <- check_type(event),
         :ok <- check_purchase_id(event) do
      {:ok, event}
    end
  end

  defp check_type(%{type: "purchase.submitted"}), do: :ok
  defp check_type(%{type: type}), do: {:error, "the type is #{inspect(type)}"}

  defp check_purchase_id(%{data: %{"purchase_id" => id}}) when is_binary(id), do: :ok

  defp check_purchase_id(%{data: %{} = data}) when not is_map_key(data, "purchase_id"),
    do: {:error, "data has no purchase_id"}

  defp check_purchase_id(%{data: %{"purchase_id" => _}}),
    do: {:error, "data.purchase_id is not a string"}

  defp check_purchase_id(_event), do: {:error, "data is not an object"}

  defp show(value) when is_binary(value), do: value
  defp show(value), do: inspect(value)

  defp excerpt(body) when byte_size(body) <= @excerpt_bytes, do: inspect(body)

  defp excerpt(body) do
    inspect(binary_part(body, 0, @excerpt_bytes)) <> " (#{byte_size(body)} bytes in all)"
  end
end
