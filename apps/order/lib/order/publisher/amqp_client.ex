defmodule Order.Publisher.AMQPClient do
  @moduledoc """
  The `Order.Publisher.Client` that reaches RabbitMQ through the `amqp`
  package.

  It names the connection `order publisher`, so the management UI shows which
  service holds it and what for, and it gives up on a connection attempt after
  5 seconds.
  """

  @behaviour Order.Publisher.Client

  @connection_name "order publisher"
  @connection_timeout 5_000

  @impl true
  def connect(url, _arg) do
    with {:ok, conn} <-
           AMQP.Connection.open(url,
             name: @connection_name,
             connection_timeout: @connection_timeout
           ),
         {:ok, chan} <- open_confirm_channel(conn) do
      {:ok, {conn, chan}}
    end
  end

  defp open_confirm_channel(conn) do
    with {:ok, chan} <- AMQP.Channel.open(conn),
         :ok <- AMQP.Confirm.select(chan) do
      {:ok, chan}
    else
      error ->
        close({conn, nil})
        error
    end
  end

  @impl true
  def watch({conn, chan}), do: [conn.pid, chan.pid]

  @impl true
  def publish({_conn, chan}, exchange, routing_key, payload, properties) do
    AMQP.Basic.publish(chan, exchange, routing_key, payload, properties)
  end

  @impl true
  def wait_for_confirms({_conn, chan}, timeout) do
    AMQP.Confirm.wait_for_confirms(chan, {timeout, :millisecond})
  end

  @impl true
  def close({conn, _chan}) do
    AMQP.Connection.close(conn)
    :ok
  catch
    # The connection is already gone.
    :exit, _ -> :ok
  end
end
