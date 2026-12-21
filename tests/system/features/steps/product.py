"""Steps about product: its batch read, how it logs each order.accepted it
consumes, the stock each order.accepted lowers, and its containers."""

import json
import time

from behave import given, then, when

from support import (
    broker,
    checks,
    contracts,
    docker,
    http,
    messages,
    scenario,
    services,
    settings,
)
from support.events import ProductPage
from support.watch import expect_none_before, poll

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
    publish(context, json.dumps(message))
    return message["data"]["order_id"]


def publish(context, body: str) -> None:
    """Publishes BODY to fennel.events with the routing key order.accepted."""
    broker.publish(
        scenario.amqp(context),
        settings.EVENTS_EXCHANGE,
        "order.accepted",
        body,
    )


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
    await_consumer(container)


def await_consumer(container: services.Container) -> None:
    """Waits until CONTAINER holds one consumer on product.order.accepted."""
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


# An outage of product's database (task 024).

# How many order.accepted the scenario publishes during the outage.
OUTAGE_MESSAGES = 2
# The quantity of each shop's SKU on each of them.
OUTAGE_QUANTITIES = {"A": 1, "B": 2}
# What the line that starts a wait for the database says, at warning level.
WAIT_MESSAGE = "waits for the database"


def waiting_for(log: str, order_ids: list[str]) -> str | None:
    """The order_id of the first warning in LOG that starts a wait for the
    database, among ORDER_IDS, or None when there is none."""
    if not order_ids:
        raise AssertionError("no order_id to look for")
    for line in log.splitlines():
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        if not isinstance(entry, dict) or "order_id" not in entry:
            continue
        if (
            entry["order_id"] in order_ids
            and entry["level"] == "WARN"
            and WAIT_MESSAGE in entry["msg"]
        ):
            return entry["order_id"]
    return None


@when("product's database stops")
def product_db_stops(context):
    # The cleanup comes first, so the database starts again even when the
    # scenario fails.
    context.add_cleanup(docker.restore, "product-db")
    docker.run(["docker", "stop", docker.container_of("product-db")], check=True)


@when(
    "several order.accepted, each with 1 of shop A's SKU and 2 of shop B's SKU, "
    "are published to fennel.events"
)
def publish_during_outage(context):
    context.added = {shop: q * OUTAGE_MESSAGES for shop, q in OUTAGE_QUANTITIES.items()}
    context.bodies = []
    context.order_ids = []
    for _ in range(OUTAGE_MESSAGES):
        message = messages.order_accepted_with(
            [(sku_id(shop), q) for shop, q in OUTAGE_QUANTITIES.items()]
        )
        body = json.dumps(message)
        publish(context, body)
        context.bodies.append(body)
        context.order_ids.append(message["data"]["order_id"])


@when("product logs that it waits for its database, with one of them in hand")
def product_waits(context):
    held = poll(
        lambda: waiting_for(docker.compose_logs("product"), context.order_ids),
        lambda found: found is not None,
        settings.EVENT_TIMEOUT,
    )
    if held is None:
        raise AssertionError(
            f"product's log holds no warning that it waits for its database, with one of the "
            f"order_ids {context.order_ids}, after {settings.EVENT_TIMEOUT:g} seconds"
        )
    # The outage goes on past several of product's checks.
    time.sleep(settings.DB_OUTAGE)


@when("product's database starts again")
def product_db_starts(context):
    docker.restore("product-db")


@then(
    "none of those order.accepted reaches product.order.accepted.dead-letter, "
    "before an order.accepted that is not valid published after them"
)
def none_dead_lettered(context):
    # The control has no lines, so product dead-letters it. The stock shows
    # each of those order.accepted is handled, so any of them the broker
    # dead-lettered would reach the dead-letter queue before the control.
    control = messages.order_accepted()
    del control["data"]["lines"]
    control_body = json.dumps(control)
    publish(context, control_body)
    expect_none_before(
        broker.DeadLetterQueue(scenario.amqp(context), QUEUE),
        lambda m: m.body.decode(errors="replace") in context.bodies,
        lambda m: m.body.decode(errors="replace") == control_body,
        "an order.accepted published during the outage",
        "the order.accepted with no lines",
    )


@given(
    "a product container of the scenario's own, on a Postgres of the scenario's own, "
    "consuming product.order.accepted"
)
def product_own_db(context):
    db = services.start_postgres(context, "product")
    container = services.start(
        context,
        "product",
        settings.BROKER_PASSWORDS["product"],
        env={"FENNEL_PRODUCT_DSN": db.dsn()},
    )
    await_consumer(container)


@when(
    "order.accepted messages are published to fennel.events until the container waits for its database"
)
def publish_until_waiting(context):
    # The broker hands the messages on the queue to the container and the
    # run's product in turn, so the container takes one of the first few.
    # The container's own log shows which it holds.
    name = context.container.name
    context.order_ids = []
    held = None
    deadline = time.monotonic() + settings.EVENT_TIMEOUT
    while held is None and time.monotonic() < deadline:
        context.order_ids.append(publish_order_accepted(context))
        held = poll(
            lambda: waiting_for(docker.logs(name), context.order_ids),
            lambda found: found is not None,
            settings.SETTLE_WINDOW,
        )
    if held is None:
        raise AssertionError(
            f"the container's log holds no warning that it waits for its database after "
            f"{settings.EVENT_TIMEOUT:g} seconds; log: {docker.logs(name)[-1000:]}"
        )
    context.held = held


@when("the container gets SIGTERM")
def terminate(context):
    name = context.container.name
    signalled = time.monotonic()
    docker.run(["docker", "kill", "--signal", "TERM", name], check=True)
    docker.run(["docker", "wait", name], timeout=settings.EVENT_TIMEOUT)
    context.stop_seconds = time.monotonic() - signalled


@then("the run's product logs the order.accepted the container held")
def run_product_takes_it(context):
    # The container never acked the message, so the run's product can take it
    # only once it is back on product.order.accepted.
    found = poll(
        lambda: logged(docker.compose_logs("product"), context.held),
        lambda found: found,
        settings.EVENT_TIMEOUT,
    )
    if not found:
        raise AssertionError(
            f"the run's product logged no order.accepted with the order_id {context.held} "
            f"after {settings.EVENT_TIMEOUT:g} seconds"
        )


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


def stock_is(want: dict[str, int]):
    def done(reply: http.Reply) -> bool:
        try:
            return services.stock(reply) == want
        except AssertionError:
            return False

    return done


@given(
    "the available quantity of shop A's SKU and of shop B's SKU, as product reports it"
)
def stock_before(context):
    context.stock_before = services.stock(services.read_stock())


@then("the available quantity of each SKU falls by the quantity ordered")
def stock_falls(context):
    want = {
        shop: context.stock_before[shop] - context.added[shop]
        for shop in services.SHOPS
    }
    got = services.stock(
        poll(services.read_stock, stock_is(want), settings.EVENT_TIMEOUT)
    )
    if got != want:
        raise AssertionError(
            f"the available quantities are {got} after {settings.EVENT_TIMEOUT:g} seconds, "
            f"want {want}, from {context.stock_before} before the checkout"
        )
    # A second decrement would show within the settle window.
    until = time.monotonic() + settings.SETTLE_WINDOW
    while time.monotonic() < until:
        got = services.stock(services.read_stock())
        if got != want:
            raise AssertionError(
                f"the available quantities moved to {got} within the settle window of "
                f"{settings.SETTLE_WINDOW:g} seconds, after reaching {want}"
            )
        time.sleep(0.5)


# The stock each order.accepted lowers (features/stock-on-acceptance.feature).
# Each step sets context.added, the quantity of each shop's SKU the
# scenario's order.accepted lower the stock by, which the demo flow's step
# "the available quantity of each SKU falls by the quantity ordered" reads.


def sku_id(shop: str) -> str:
    return services.shop_sku(shop)["sku_id"]


@when(
    "an order.accepted with {quantity_a:d} of shop A's SKU and {quantity_b:d} of shop B's SKU "
    "is published to fennel.events"
)
def publish_for_both(context, quantity_a, quantity_b):
    context.added = {"A": quantity_a, "B": quantity_b}
    message = messages.order_accepted_with(
        [(sku_id("A"), quantity_a), (sku_id("B"), quantity_b)]
    )
    publish(context, json.dumps(message))


@when(
    "an order.accepted with {quantity:d} of shop {shop}'s SKU is published to fennel.events twice"
)
def publish_twice(context, quantity, shop):
    context.added = {s: 0 for s in services.SHOPS} | {shop: quantity}
    body = json.dumps(messages.order_accepted_with([(sku_id(shop), quantity)]))
    publish(context, body)
    publish(context, body)


@when(
    "an order.accepted with {quantity:d} of shop {shop}'s SKU is published to fennel.events after it"
)
def publish_after(context, quantity, shop):
    # product handles one message at a time, in the order of its queue, so
    # once this one's decrement shows, so has every decrement the messages
    # before it made.
    if context.added[shop] != 0:
        raise AssertionError(f"the scenario already lowers shop {shop}'s SKU")
    context.added[shop] = quantity
    publish(
        context,
        json.dumps(messages.order_accepted_with([(sku_id(shop), quantity)])),
    )


def missing_sku_id() -> str:
    """An SKU id product lacks: the first missing id in product's SkuBatch
    example, which the seed does not hold."""
    batch = contracts.openapi_example("product.openapi.yaml", "SkuBatch")
    return batch["missing"][0]


@when(
    "an order.accepted with {missing:d} of an SKU product lacks and {quantity:d} of shop {shop}'s SKU "
    "is published to fennel.events"
)
def publish_with_missing(context, missing, quantity, shop):
    context.added = {s: 0 for s in services.SHOPS} | {shop: quantity}
    message = messages.order_accepted_with(
        [(missing_sku_id(), missing), (sku_id(shop), quantity)]
    )
    context.published = json.dumps(message)
    publish(context, context.published)


@then(
    "the order.accepted does not reach product.order.accepted.dead-letter, "
    "before an order.accepted that is not valid published after it"
)
def not_dead_lettered(context):
    # The control has no lines, so product dead-letters it. product handles
    # one message at a time, in the order of its queue, so the order.accepted
    # would reach the dead-letter queue before the control.
    control = messages.order_accepted()
    del control["data"]["lines"]
    control_body = json.dumps(control)
    publish(context, control_body)
    expect_none_before(
        broker.DeadLetterQueue(scenario.amqp(context), QUEUE),
        lambda m: m.body.decode(errors="replace") == context.published,
        lambda m: m.body.decode(errors="replace") == control_body,
        "the order.accepted with the SKU product lacks",
        "the order.accepted with no lines",
    )
