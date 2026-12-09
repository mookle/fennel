"""Where the suite finds the run's stack, the values compose.yaml gives it,
and the times it waits by.

run.sh passes the run's project, its network and each image in the
environment, so no support or step code holds one of them as a literal.
"""

import os

# How long a step waits for an event to arrive.
EVENT_TIMEOUT = 30.0
# How long a step that asserts exactly N events keeps reading after the Nth
# arrives, so that one more would show. A log line that must appear once is
# held to the same window.
SETTLE_WINDOW = 3.0

# The label every container a scenario starts with docker run carries, with
# the run's project as its value, so run.sh removes any a scenario leaves.
RUN_LABEL = "fennel.system.run"

# Each service on the run's network, by Compose service name and container
# port (compose.yaml).
CART_URL = "http://cart:4000"
PRODUCT_URL = "http://product:8080"
ORDER_URL = "http://order:4001"
MANAGEMENT_URL = "http://rabbitmq:15672/api"
AMQP_HOST = "rabbitmq"
AMQP_PORT = 5672

# The product URL compose.yaml gives cart.
PRODUCT_URL_FOR_CART = "http://product:8080/v1"
# The token product accepts from dev (compose.yaml).
PRODUCT_DEV_TOKEN = "dev-token"
# The DSNs compose.yaml gives product and order.
PRODUCT_DSN = "postgres://product:product@product-db:5432/product"
ORDER_DSN = "postgres://order:order@order-db:5432/order"

# The broker's users and passwords, from the comment beside rabbitmq in
# compose.yaml. dev is the operator user the suite reads the broker as.
DEV_USER = "dev"
BROKER_PASSWORDS = {
    "cart": "cart-password",
    "order": "order-password",
    "product": "product-password",
    "dev": "dev-password",
}

EVENTS_EXCHANGE = "fennel.events"
DEAD_LETTER_EXCHANGE = "fennel.dead-letter"

# Each service that publishes a port: its port variable, its default host port
# and its container port (compose.yaml).
PUBLISHED_PORTS = {
    "product": ("FENNEL_PRODUCT_HOST_PORT", "8080", 8080),
    "product-db": ("FENNEL_PRODUCT_DB_HOST_PORT", "54321", 5432),
    "cart": ("FENNEL_CART_HOST_PORT", "4000", 4000),
    "order": ("FENNEL_ORDER_HOST_PORT", "4001", 4001),
    "order-db": ("FENNEL_ORDER_DB_HOST_PORT", "54322", 5432),
    "rabbitmq": ("FENNEL_RABBITMQ_HOST_PORT", "15672", 15672),
}
AMQP_CONTAINER_PORT = 5672


def env(name: str) -> str:
    """The value of the variable NAME, which run.sh sets. It fails when the
    variable is unset or empty."""
    value = os.environ[name]
    if not value.strip():
        raise RuntimeError(f"{name} is empty; run the suite with tests/system/run.sh")
    return value


def run_project() -> str:
    return env("FENNEL_RUN_PROJECT")


def run_network() -> str:
    return env("FENNEL_RUN_NETWORK")


def repo_dir() -> str:
    return env("FENNEL_REPO_DIR")


def image(service: str) -> str:
    """The image of SERVICE, one of product, cart and order."""
    return env(f"FENNEL_{service.upper()}_IMAGE")
