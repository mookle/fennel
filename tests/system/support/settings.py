"""Where the suite finds the run's stack, the values compose.yaml gives it,
and the times it waits by.

run.sh passes the run's project, its network and each image in the
environment, so no support or step code holds one of them as a literal.
"""

import os

# How long a step waits for something that has started to happen: an event
# to arrive, a log line to appear, a reply to change.
EVENT_TIMEOUT = 30.0
# How long a step waits for a container to start and serve.
START_TIMEOUT = 60.0
# How long a step that asserts exactly N events keeps reading after the Nth
# arrives, so that one more would show.
SETTLE_WINDOW = 3.0
# How long a scenario keeps product's database stopped once product waits
# for it. Before product waited, a failed write took about 2 seconds with its
# database stopped, so the 2 messages of the scenario spent the delivery limit
# of 20 in about 80 seconds. This is longer, so the scenario fails against
# that code.
DB_OUTAGE = 90.0
# How long a scenario keeps order's database stopped once order waits for it.
# Before order waited, a failed write took about 4 seconds with its database
# stopped, until the pool dropped the request, so the 2 messages of the
# scenario spent the delivery limit of 20 in about 160 seconds. This is
# longer, so the scenario fails against that code.
ORDER_DB_OUTAGE = 180.0
# How long a step waits for order's work after its database starts again.
# order's connections to the database come back up to about 30 seconds after
# it does, because order keeps DBConnection's default backoff.
DB_RECONNECT_TIMEOUT = EVENT_TIMEOUT + 30.0
# How often the broker's management API refreshes the queue counts it
# reports: RabbitMQ's default collect_statistics_interval, which
# rabbitmq/rabbitmq.conf leaves unset.
STATS_INTERVAL = 5.0
# How long a step that reads the queue counts through the management API
# waits for them to stay empty. It spans two refreshes, so at least one full
# refresh falls inside it after the first empty read, and the counts it sees
# at the end are not the sample it saw at the start.
QUEUE_SETTLE_WINDOW = 2 * STATS_INTERVAL

# The label every container a scenario starts with docker run carries, with
# the run's project as its value, so run.sh removes any a scenario leaves.
RUN_LABEL = "fennel.system.run"

# Each service on the run's network, by Compose service name and container
# port (compose.yaml).
CART_URL = "http://cart:4000"
PRODUCT_URL = "http://product:8080"
MANAGEMENT_URL = "http://rabbitmq:15672/api"
AMQP_HOST = "rabbitmq"
AMQP_PORT = 5672
# The port each service listens on inside its container.
CART_PORT = 4000
PRODUCT_PORT = 8080
ORDER_PORT = 4001

# The product URL compose.yaml gives cart.
PRODUCT_URL_FOR_CART = "http://product:8080/v1"
# The token product accepts from cart, and the one it accepts from dev
# (compose.yaml).
CART_TOKEN = "cart-token"
PRODUCT_DEV_TOKEN = "dev-token"
# The DSNs compose.yaml gives product and order.
PRODUCT_DSN = "postgres://product:product@product-db:5432/product"
ORDER_DSN = "postgres://order:order@order-db:5432/order"
# Hosts on the run's network that accept no AMQP connection: each runs, but
# listens on its own port only.
NO_BROKER_HOSTS = {"cart": "product", "order": "order-db", "product": "product-db"}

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
