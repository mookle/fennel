import Config

# The tests call the router directly, so the test run starts no listener and
# never contends for the port with a running container.
config :cart, server: config_env() != :test

# The tests stub product with Req.Test, so the URL and token are placeholders
# that reach no server. The stub answers without waiting, and the retry waits
# drop to zero, so a test of a product that keeps failing stays quick. The
# release sets the URL and token in runtime.exs and leaves Req's options alone.
if config_env() == :test do
  config :cart,
    product_url: "http://product.test/v1",
    product_token: "test-token-5d1c",
    product_req_options: [plug: {Req.Test, Cart.ProductClient}, retry_delay: 0]
end
