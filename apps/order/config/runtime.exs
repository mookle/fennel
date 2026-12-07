import Config

# Read at start, not at compile time, so one release image serves on any port.
# Unset means 4001. A set value must be a port number, and an empty or
# whitespace-only value stops the start with an error that names the variable.
port =
  case System.get_env("FENNEL_ORDER_PORT") do
    nil ->
      4001

    value ->
      case Integer.parse(String.trim(value)) do
        {port, ""} when port in 1..65535 ->
          port

        _ ->
          raise "environment variable FENNEL_ORDER_PORT is empty or not a port number; the release cannot start with it"
      end
  end

config :order, port: port

# The release refuses to start without the URL of its database, and the URL
# of the broker with order's credentials. Only the release reads them, so mix
# test needs neither. A value of only whitespace counts as empty.
if config_env() == :prod do
  required = fn name ->
    value = System.get_env(name)

    if value == nil or String.trim(value) == "" do
      raise "environment variable #{name} is missing or empty; the release cannot start without it"
    end

    value
  end

  config :order, Order.Repo, url: required.("FENNEL_ORDER_DSN")
  config :order, amqp_url: required.("FENNEL_ORDER_AMQP_URL")
end
