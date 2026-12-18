defmodule Order.Consumer do
  @moduledoc """
  The Broadway pipeline that consumes `purchase.submitted` from the queue
  `order.purchase.submitted`.

  For each valid message, it logs the message once at info level, then:

    1. `Order.Orders.create/1` creates one Order per shop of the Purchase, in
       one transaction, unless `processed_events` holds its `purchase_id`.
    2. `Order.Acceptance.run/2` runs the acceptance policy on each Order of
       the Purchase that is still `placed`, a redelivery's included.
    3. `Order.Accepted` publishes the `order.accepted` of each accepted Order
       of the Purchase, a redelivery's included, in one request.
    4. It acks the message once the broker has confirmed every message that
       publishes, or at once when there is none.

  A redelivery creates nothing, and publishes the `order.accepted` of the
  Purchase's accepted Orders again. A Purchase whose Orders were stored but
  whose `order.accepted` never reached the broker would otherwise lose them
  for good. `product` dedupes `order.accepted` on `order_id`.

  When the database raises or the publish fails, the message goes back to
  the queue with a requeue, so the broker delivers it again, and the Orders
  stored so far stay as they are. A message the queue delivers more than 20
  times is dead-lettered (task 012).

  `Order.Purchase` defines a valid message's `data`. The pipeline logs any
  message that is not valid once at warning level, with the reason and up to
  the first 200 bytes of its body, stores and publishes nothing, and rejects
  it without requeue, so the broker dead-letters it to
  `order.purchase.submitted.dead-letter`.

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
    * `:policy` - the acceptance policy, a function of one Order, as
      `Order.Acceptance.run/2` takes it. `&Order.Acceptance.policy/1` by
      default. The tests set one that rejects.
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
      context: %{
        publisher: Keyword.get(opts, :publisher, Order.Publisher),
        policy: Keyword.get(opts, :policy, &Order.Acceptance.policy/1)
      }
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
  def handle_message(_processor, %Message{} = message, %{publisher: publisher, policy: policy}) do
    case purchase_submitted(message.data) do
      {:ok, event, purchase} ->
        purchase_id = purchase.purchase_id

        Logger.info("consumed id=#{show(event.id)} type=#{event.type} purchase_id=#{purchase_id}")

        # A redelivery creates nothing, and goes on to accept and publish.
        # An exception from the database fails the message, which goes back
        # to the queue.
        {:ok, _created_or_redelivery} = Order.Orders.create(purchase)
        :ok = Order.Acceptance.run(purchase_id, policy)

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
  `type` `purchase.submitted` and an object `data` that `Order.Purchase`
  reads as a Purchase. Returns the envelope and the Purchase, or
  `{:error, reason}` naming the first check that fails.
  """
  @spec purchase_submitted(binary()) ::
          {:ok, Order.Event.t(), Order.Purchase.t()} | {:error, String.t()}
  def purchase_submitted(body) do
    with {:ok, event} <- Order.Event.decode(body),
         :ok <- check_type(event),
         :ok <- check_data(event),
         {:ok, purchase} <- Order.Purchase.from_data(event.data) do
      {:ok, event, purchase}
    end
  end

  defp check_type(%{type: "purchase.submitted"}), do: :ok
  defp check_type(%{type: type}), do: {:error, "the type is #{inspect(type)}"}

  defp check_data(%{data: %{}}), do: :ok
  defp check_data(%{data: nil}), do: {:error, "data is missing or null"}
  defp check_data(_event), do: {:error, "data is not an object"}

  defp show(value) when is_binary(value), do: value
  defp show(value), do: inspect(value)

  defp excerpt(body) when byte_size(body) <= @excerpt_bytes, do: inspect(body)

  defp excerpt(body) do
    inspect(binary_part(body, 0, @excerpt_bytes)) <> " (#{byte_size(body)} bytes in all)"
  end
end
