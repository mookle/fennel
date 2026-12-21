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

  When the publish fails, the message goes back to the queue at once with a
  requeue, so the broker delivers it again, and the Orders stored so far stay
  as they are. A message the queue delivers more than 20 times is
  dead-lettered (task 012).

  ## A database failure

  When a read or a write of steps 1 to 3 fails, the pipeline checks the
  database straight away with `Order.Health.check/0`, which gives up after 2
  seconds. When the database answers, the failure is the message's own: it
  goes back to the queue at once with a requeue, as a failed publish does,
  and Broadway logs the exception.

  When the database does not answer, the pipeline waits for it, so that an
  outage does not spend the message's deliveries. It holds the message,
  neither acked nor rejected, and since its one processor takes one message
  at a time, it handles no other. It checks the database again 2 seconds
  after each check ends. Once a check succeeds, the message goes back to the
  queue with a requeue, and the pipeline carries on with the next. It logs
  the start of the wait once at warning level, with the failure and the
  `purchase_id`, and its end once at info level, and nothing for the failed
  checks between them.

  The wait monitors `Order.Consumer.Lifeline`, which stops first when `order`
  shuts down. When it stops, the wait ends at once, and the message goes
  back to the queue with a requeue. While it is not running, a database
  failure starts no wait, and the message goes back at once. Once the
  database has failed while `order` shuts down, each message Broadway still
  hands over as it drains goes back at once, without a read or a write. An
  attempt on a database that is down takes seconds, and with up to 10
  messages fetched, the attempts would hold `order` past Docker's stop
  timeout.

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
    * `:check` - the check of the database, a function of no arguments that
      returns `:ok` when the database answers. `&Order.Health.check/0` by
      default.
    * `:check_interval` - the pause between the end of one check and the
      start of the next during a wait, in milliseconds. 2000 by default.
    * `:lifeline` - the `Order.Consumer.Lifeline` the wait monitors,
      `Order.Consumer.Lifeline` by default.
  """

  use Broadway

  require Logger

  alias Broadway.Message

  @queue "order.purchase.submitted"

  # The longest a message body may be in a log line.
  @excerpt_bytes 200

  # The pause between two checks of the database while the pipeline waits
  # for it, in milliseconds.
  @check_interval 2_000

  # The key of the mark that the database failed while order shuts down.
  @failed_in_shutdown {__MODULE__, :failed_in_shutdown}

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
        policy: Keyword.get(opts, :policy, &Order.Acceptance.policy/1),
        check: Keyword.get(opts, :check, &Order.Health.check/0),
        check_interval: Keyword.get(opts, :check_interval, @check_interval),
        lifeline: Keyword.get(opts, :lifeline, Order.Consumer.Lifeline)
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

  @doc "The pause between two checks of the database during a wait, in milliseconds."
  def check_interval, do: @check_interval

  @doc false
  def amqp_url, do: Application.get_env(:order, :amqp_url)

  @impl true
  def handle_message(_processor, %Message{} = message, context) do
    case purchase_submitted(message.data) do
      {:ok, event, purchase} ->
        Logger.info(
          "consumed id=#{show(event.id)} type=#{event.type} purchase_id=#{purchase.purchase_id}"
        )

        handle_purchase(message, purchase, context)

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

  defp handle_purchase(message, purchase, %{publisher: publisher} = context) do
    purchase_id = purchase.purchase_id

    if failed_in_shutdown?(context) do
      # Each attempt on a database that is down takes seconds, and the
      # messages Broadway hands over as it drains would hold up the exit.
      Message.failed(message, {:database_failed, "order is shutting down"})
    else
      handle_stored(message, purchase_id, store(purchase, context.policy), publisher, context)
    end
  end

  defp handle_stored(message, purchase_id, stored, publisher, context) do
    case stored do
      {:ok, events} ->
        case Order.Accepted.publish_events(publisher, events) do
          :ok ->
            message

          # Order.Publisher has logged the failure. The message goes back to
          # the queue.
          {:error, reason} ->
            Message.failed(message, {:publish_failed, reason})
        end

      {:error, kind, reason, stacktrace} ->
        database_failed(message, purchase_id, {kind, reason, stacktrace}, context)
    end
  end

  # Creates the Orders, runs the policy, and reads the order.accepted to
  # publish: every read and write the message takes. A redelivery creates
  # nothing, and goes on to accept and publish.
  defp store(purchase, policy) do
    {:ok, _created_or_redelivery} = Order.Orders.create(purchase)
    :ok = Order.Acceptance.run(purchase.purchase_id, policy)
    {:ok, Order.Accepted.events(purchase.purchase_id)}
  catch
    kind, reason -> {:error, kind, reason, __STACKTRACE__}
  end

  # The message goes back to the queue with a requeue in every case. Only
  # when the database does not answer does the pipeline wait for it first.
  defp database_failed(message, purchase_id, {kind, reason, stacktrace} = failure, context) do
    case GenServer.whereis(context.lifeline) do
      # order is shutting down, so the failure starts no wait.
      nil ->
        mark_failed_in_shutdown()
        Message.failed(message, {:database_failed, describe(failure)})

      lifeline ->
        # The monitor goes first, so a lifeline that stops during the first
        # check still ends the wait.
        monitor = Process.monitor(lifeline)

        case check(context.check, monitor) do
          # The database answers, so the failure is the message's own.
          # Broadway logs the exception and requeues the message, as it did
          # before the wait.
          :ok ->
            Process.demonitor(monitor, [:flush])
            :erlang.raise(kind, reason, stacktrace)

          :stopping ->
            mark_failed_in_shutdown()
            Message.failed(message, {:database_failed, describe(failure)})

          :unavailable ->
            Logger.warning(
              "waits for the database, which does not answer, before it requeues " <>
                "purchase_id=#{purchase_id}; the database failed: #{describe(failure)}"
            )

            if wait(context, monitor, purchase_id) == :stopping, do: mark_failed_in_shutdown()
            Message.failed(message, {:database_failed, describe(failure)})
        end
    end
  end

  # Once order is shutting down and the database has failed, the processor
  # requeues each message it still gets without a read or a write. Broadway's
  # processor keeps no state that handle_message/3 can change, so the mark
  # lives in the processor's own process dictionary, and ends with it.
  defp mark_failed_in_shutdown, do: Process.put(@failed_in_shutdown, true)

  defp failed_in_shutdown?(context),
    do: Process.get(@failed_in_shutdown, false) and GenServer.whereis(context.lifeline) == nil

  # Checks the database every check_interval after the last check ends,
  # until a check succeeds, and returns :back, or the lifeline stops, and
  # returns :stopping.
  defp wait(context, monitor, purchase_id) do
    receive do
      {:DOWN, ^monitor, :process, _pid, _reason} -> stopped_waiting(purchase_id)
    after
      context.check_interval ->
        case check(context.check, monitor) do
          :ok ->
            Process.demonitor(monitor, [:flush])

            Logger.info(
              "the database answers again, so it requeues purchase_id=#{purchase_id} " <>
                "and carries on"
            )

            :back

          :unavailable ->
            wait(context, monitor, purchase_id)

          :stopping ->
            stopped_waiting(purchase_id)
        end
    end
  end

  defp stopped_waiting(purchase_id) do
    Logger.info(
      "stops waiting for the database, because order is shutting down, and requeues " <>
        "purchase_id=#{purchase_id}"
    )

    :stopping
  end

  # Runs CHECK in a task of its own, so that a lifeline that stops while the
  # check runs ends the wait at once. Returns :ok, :unavailable, or
  # :stopping when the lifeline stops first. A check that crashes counts as
  # unavailable.
  defp check(check, monitor) do
    task = Task.Supervisor.async_nolink(Order.Health.TaskSupervisor, check)

    receive do
      {ref, result} when ref == task.ref ->
        Process.demonitor(task.ref, [:flush])
        if result == :ok, do: :ok, else: :unavailable

      {:DOWN, ref, :process, _pid, _reason} when ref == task.ref ->
        :unavailable

      {:DOWN, ^monitor, :process, _pid, _reason} ->
        Task.shutdown(task, :brutal_kill)
        :stopping
    end
  end

  # One line, such as "** (DBConnection.ConnectionError) connection not
  # available", with no stacktrace.
  defp describe({kind, reason, stacktrace}),
    do: kind |> Exception.format_banner(reason, stacktrace) |> String.replace("\n", " ")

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
