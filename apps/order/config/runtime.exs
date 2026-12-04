import Config

# Read at start, not at compile time, so one release image serves on any port.
config :order, port: String.to_integer(System.get_env("FENNEL_ORDER_PORT", "4001"))

# The release refuses to start without the URL of its database. Only the
# release reads it, so mix test needs none. A value of only whitespace counts
# as empty.
if config_env() == :prod do
  required = fn name ->
    value = System.get_env(name)

    if value == nil or String.trim(value) == "" do
      raise "environment variable #{name} is missing or empty; the release cannot start without it"
    end

    value
  end

  config :order, Order.Repo, url: required.("FENNEL_ORDER_DSN")
end
