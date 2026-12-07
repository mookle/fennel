defmodule Order.FakeAckClient do
  @moduledoc """
  Stands in for the client through which the `broadway_rabbitmq` producer
  acks and rejects a message, so a test can drive the producer's own
  acknowledger without a broker.

  `acknowledger/1` builds the acknowledger the producer gives each message it
  delivers, with the `:on_success` and `:on_failure` of
  `Order.Consumer.producer_options/0`. Pass it as the `:acknowledger` option of
  `Broadway.test_message/3`. Each ack or reject comes to the test process as
  `{:fake_ack, ref, delivery_tag}` or `{:fake_reject, ref, delivery_tag, opts}`.
  """

  @doc "The acknowledger function for `Broadway.test_message/3`, with `delivery_tag`."
  def acknowledger(delivery_tag) do
    options = Order.Consumer.producer_options()

    fn _data, {pid, ref} ->
      {BroadwayRabbitMQ.Producer, {pid, ref},
       %{
         delivery_tag: delivery_tag,
         client: __MODULE__,
         redelivered: false,
         on_success: Keyword.fetch!(options, :on_success),
         on_failure: Keyword.fetch!(options, :on_failure)
       }}
    end
  end

  def ack({pid, ref}, delivery_tag) do
    send(pid, {:fake_ack, ref, delivery_tag})
    :ok
  end

  def reject({pid, ref}, delivery_tag, opts) do
    send(pid, {:fake_reject, ref, delivery_tag, opts})
    :ok
  end
end
