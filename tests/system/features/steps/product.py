"""Steps about product: its batch read, how it logs each order.accepted it
consumes, and its containers."""

import json
import time

from behave import given, then, when

from support import (
    broker,
    checks,
    docker,
    http,
    messages,
    scenario,
    services,
    settings,
)
from support.events import ProductPage, SkuBatch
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


# The demo flow (features/demo-flow.feature).

# The largest page GET /v1/products serves (contracts/product.openapi.yaml).
MAX_PAGE_SIZE = 100


@when("a client lists the catalogue")
def lists_catalogue(context):
    context.replies["list"] = http.call(
        "GET",
        f"{settings.PRODUCT_URL}/v1/products?page_size={MAX_PAGE_SIZE}",
        token=settings.PRODUCT_DEV_TOKEN,
    )


@then("the list replies 200 and holds the product of shop A's SKU and of shop B's SKU")
def list_holds_products(context):
    reply = context.replies["list"]
    checks.status(reply, 200)
    got = {(p.id, p.shop_id) for p in reply.decode(ProductPage).items}
    for shop in services.SHOPS:
        sku = services.shop_sku(shop)
        want = (sku["product_id"], sku["shop_id"])
        if want not in got:
            raise AssertionError(
                f"the list does not hold the product {want[0]} of {want[1]}; it holds {sorted(got)}"
            )


def read_stock() -> http.Reply:
    """GET /v1/skus:batchGet for the SKU of each shop of the demo flow."""
    ids = "&".join(f"sku_ids={services.shop_sku(s)['sku_id']}" for s in services.SHOPS)
    return http.call(
        "GET",
        f"{settings.PRODUCT_URL}/v1/skus:batchGet?{ids}",
        token=settings.PRODUCT_DEV_TOKEN,
    )


def stock(reply: http.Reply) -> dict[str, int]:
    """The available quantity of the SKU of each shop in REPLY, by shop. It
    fails unless the reply is 200 and holds each SKU once."""
    checks.status(reply, 200)
    items = reply.decode(SkuBatch).items
    quantities = {}
    for shop in services.SHOPS:
        sku_id = services.shop_sku(shop)["sku_id"]
        found = [item.available_quantity for item in items if item.sku_id == sku_id]
        if len(found) != 1:
            raise AssertionError(
                f"the batch read holds the SKU {sku_id} {len(found)} times, want once; {reply.describe()}"
            )
        quantities[shop] = found[0]
    return quantities


def stock_is(want: dict[str, int]):
    def done(reply: http.Reply) -> bool:
        try:
            return stock(reply) == want
        except AssertionError:
            return False

    return done


@given(
    "the available quantity of shop A's SKU and of shop B's SKU, as product reports it"
)
def stock_before(context):
    context.stock_before = stock(read_stock())


@then("the available quantity of each SKU falls by the quantity ordered")
def stock_falls(context):
    want = {
        shop: context.stock_before[shop] - context.added[shop]
        for shop in services.SHOPS
    }
    got = stock(poll(read_stock, stock_is(want), settings.EVENT_TIMEOUT))
    if got != want:
        raise AssertionError(
            f"the available quantities are {got} after {settings.EVENT_TIMEOUT:g} seconds, "
            f"want {want}, from {context.stock_before} before the checkout"
        )
    # A second decrement would show within the settle window.
    until = time.monotonic() + settings.SETTLE_WINDOW
    while time.monotonic() < until:
        got = stock(read_stock())
        if got != want:
            raise AssertionError(
                f"the available quantities moved to {got} within the settle window of "
                f"{settings.SETTLE_WINDOW:g} seconds, after reaching {want}"
            )
        time.sleep(0.5)
