"""Steps about product: its batch read, how it logs each order.accepted it
consumes, and its containers."""

import json
import time

from behave import given, then, when

from support import broker, docker, http, messages, scenario, services, settings
from support.watch import poll

QUEUE = "product.order.accepted"


@given("product resolves SKUs")
def product_resolves(context):
    # product may still be migrating its database when the run starts.
    url = f"{settings.PRODUCT_URL}/v1/skus:batchGet?sku_ids={services.item_sku_id()}"
    reply = poll(
        lambda: http.call("GET", url, token=settings.PRODUCT_DEV_TOKEN),
        lambda r: r.status == 200,
        settings.START_TIMEOUT,
    )
    if reply.status != 200:
        raise AssertionError(
            f"product did not resolve SKUs within {settings.START_TIMEOUT:g} seconds; {reply.describe()}"
        )


def publish_order_accepted(context) -> str:
    """Publishes a valid order.accepted with a new order_id, and returns the
    order_id."""
    message = messages.order_accepted()
    broker.publish(
        scenario.amqp(context),
        settings.EVENTS_EXCHANGE,
        "order.accepted",
        json.dumps(message),
    )
    return message["data"]["order_id"]


def logged(log: str, order_id: str) -> bool:
    """Whether LOG holds a JSON line whose order_id is ORDER_ID."""
    if not order_id:
        raise AssertionError("no order_id to look for")
    for line in log.splitlines():
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        if (
            isinstance(entry, dict)
            and "order_id" in entry
            and entry["order_id"] == order_id
        ):
            return True
    return False


@then("product logs a new order.accepted")
def product_works(context):
    order_id = publish_order_accepted(context)
    found = poll(
        lambda: logged(docker.compose_logs("product"), order_id),
        lambda found: found,
        settings.EVENT_TIMEOUT,
    )
    if not found:
        raise AssertionError(
            f"product's log holds no order.accepted with the order_id {order_id} "
            f"after {settings.EVENT_TIMEOUT:g} seconds"
        )


# SIGTERM (Outcome 13).

# How many order.accepted the scenario publishes before the signal.
SIGTERM_MESSAGES = 6


@given("a product container of the scenario's own, consuming product.order.accepted")
def product_consuming(context):
    container = services.start(context, "product", settings.BROKER_PASSWORDS["product"])
    ip = docker.ip_on_network(container.name)
    n = poll(
        lambda: broker.consumers_from(QUEUE, ip),
        lambda n: n == 1,
        settings.START_TIMEOUT,
    )
    if n != 1:
        raise AssertionError(
            f"the container holds {n} consumers on {QUEUE} after {settings.START_TIMEOUT:g} seconds, want 1"
        )


@when(
    "order.accepted messages are published to fennel.events, and the container gets SIGTERM straight after"
)
def publish_and_terminate(context):
    context.order_ids = [
        publish_order_accepted(context) for _ in range(SIGTERM_MESSAGES)
    ]
    name = context.container.name
    signalled = time.monotonic()
    docker.run(["docker", "kill", "--signal", "TERM", name], check=True)
    docker.run(["docker", "wait", name], timeout=settings.EVENT_TIMEOUT)
    context.stop_seconds = time.monotonic() - signalled


@then("the container exits 0 within {seconds:d} seconds of the signal")
def exits_zero(context, seconds):
    name = context.container.name
    state = docker.inspect(name, "{{.State.ExitCode}} {{.State.Running}}")
    if state != "0 false" or context.stop_seconds >= seconds:
        raise AssertionError(
            f"the container's exit code and running state are {state!r}, "
            f"{context.stop_seconds:.1f} seconds after SIGTERM; log: {docker.logs(name)[-500:]}"
        )


@then("the container or the run's product logs each of those order.accepted")
def each_logged(context):
    container_log = docker.logs(context.container.name)

    def missing() -> list[str]:
        run_log = docker.compose_logs("product")
        return [
            i
            for i in context.order_ids
            if not logged(container_log, i) and not logged(run_log, i)
        ]

    left = poll(missing, lambda m: not m, settings.EVENT_TIMEOUT)
    if left:
        raise AssertionError(f"no product logged the order_ids {left}")
