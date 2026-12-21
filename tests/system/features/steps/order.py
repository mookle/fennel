"""Steps about order: how it turns a Purchase into one order.accepted for each
shop, and its containers."""

import json
import time

from behave import given, then, when

from support import broker, checks, docker, messages, scenario, services, settings
from support.events import CheckoutAccepted, Envelope, OrderAccepted, PurchaseSubmitted
from support.payload import decode, decode_json
from support.watch import expect_exactly, expect_none_before, poll, wait_for


def accepted_data(message: broker.Message) -> OrderAccepted:
    return decode(OrderAccepted, decode_json(Envelope, message.body).data)


def carries(purchase_id: str):
    """Matches an order.accepted whose data.purchase_id is PURCHASE_ID."""
    if not purchase_id:
        raise AssertionError("no purchase_id to match")

    def match(message: broker.Message) -> bool:
        return (
            message.routing_key == "order.accepted"
            and accepted_data(message).purchase_id == purchase_id
        )

    return match


def shops_of(purchase: PurchaseSubmitted) -> dict[str, list[tuple[str, int]]]:
    """The SKU ids and quantities of the lines of each shop of PURCHASE."""
    shops: dict[str, list[tuple[str, int]]] = {}
    for line in purchase.lines:
        shops.setdefault(line.shop_id, []).append((line.sku_id, line.quantity))
    if len(shops) < 2:
        raise AssertionError(
            f"the Purchase has lines of the shops {sorted(shops)}, so the split proves little"
        )
    return shops


def one_per_shop(
    queue: broker.TestQueue,
    purchase: PurchaseSubmitted,
    timeout: float = settings.EVENT_TIMEOUT,
) -> list[broker.Message]:
    """Reads exactly one order.accepted with the purchase_id of PURCHASE for
    each of its shops off QUEUE, and returns them."""
    return one_per_shop_of_each(queue, [purchase], timeout)


def one_per_shop_of_each(
    queue: broker.TestQueue,
    purchases: list[PurchaseSubmitted],
    timeout: float = settings.EVENT_TIMEOUT,
) -> list[broker.Message]:
    """Reads exactly one order.accepted for each shop of each of PURCHASES
    off QUEUE, all in one read, and returns them. A read for one Purchase at
    a time would drop the others' as it went."""
    if not purchases:
        raise AssertionError("no Purchase to match")
    shops = {p.purchase_id: shops_of(p) for p in purchases}
    matchers = [carries(p.purchase_id) for p in purchases]
    received = expect_exactly(
        queue,
        lambda m: any(match(m) for match in matchers),
        sum(len(s) for s in shops.values()),
        "order.accepted with one of the purchase_ids",
        timeout=timeout,
    )
    for purchase_id, want in shops.items():
        got = sorted(
            accepted_data(m).shop_id
            for m in received
            if accepted_data(m).purchase_id == purchase_id
        )
        if got != sorted(want):
            raise AssertionError(
                f"the order.accepted of {purchase_id} are for the shops {got}, "
                f"want one for each of {sorted(want)}"
            )
    return received


def publish(context, routing_key: str, body: str) -> None:
    broker.publish(scenario.amqp(context), settings.EVENTS_EXCHANGE, routing_key, body)


def publish_purchase(context) -> PurchaseSubmitted:
    """Publishes a valid purchase.submitted with a new purchase_id, and returns
    its data."""
    message = messages.purchase_submitted()
    publish(context, "purchase.submitted", json.dumps(message))
    return decode(PurchaseSubmitted, message["data"])


@given("order has handled every Purchase submitted before")
def order_caught_up(context):
    # order handles one message at a time, in the order of its queue. Once it
    # has published the order.accepted for a Purchase published now, it has
    # published every order.accepted it will for the Purchases before it, and
    # the test queue has received them, so reading past them leaves none of
    # them to count.
    one_per_shop(context.queues["order.accepted"], publish_purchase(context))


@then(
    "exactly one order.accepted for each shop of the purchase.submitted reaches the test queue"
)
def accepted_per_shop(context):
    purchase = decode(
        PurchaseSubmitted, decode_json(Envelope, context.submitted.body).data
    )
    context.purchase = purchase
    context.accepted = one_per_shop(context.queues["order.accepted"], purchase)


@then(
    "each order.accepted carries that purchase_id, a lowercase UUIDv7 order_id of its own, "
    "and the SKU ids and quantities of its shop's lines"
)
def accepted_contents(context):
    shops = shops_of(context.purchase)
    order_ids = []
    for message in context.accepted:
        data = accepted_data(message)
        if data.purchase_id != context.purchase_id:
            raise AssertionError(
                f"data.purchase_id is {data.purchase_id}, want {context.purchase_id}"
            )
        checks.uuidv7(data.order_id, "an order_id")
        order_ids.append(data.order_id)
        # The lines of an order.accepted follow no set order, so the step
        # compares them sorted.
        lines = sorted((line.sku_id, line.quantity) for line in data.lines)
        if lines != sorted(shops[data.shop_id]):
            raise AssertionError(
                f"the lines of {data.shop_id} are {lines}, want {sorted(shops[data.shop_id])}"
            )
    if len(set(order_ids)) != len(order_ids):
        raise AssertionError(f"the order_ids {order_ids} are not distinct")


@then(
    "each order.accepted gives one time as both its accepted_at and its occurred_at, "
    "and has a lowercase UUIDv7 envelope id of its own"
)
def accepted_times_and_ids(context):
    ids = []
    for message in context.accepted:
        envelope = decode_json(Envelope, message.body)
        data = accepted_data(message)
        if data.accepted_at != envelope.occurred_at:
            raise AssertionError(
                f"data.accepted_at is {data.accepted_at}, and occurred_at is "
                f"{envelope.occurred_at}, want the same time"
            )
        checks.uuidv7(envelope.id, "an envelope id")
        ids.append(envelope.id)
    if len(set(ids)) != len(ids):
        raise AssertionError(f"the envelope ids {ids} are not distinct")


# A Purchase delivered again (task 021, Outcome 11 and 13).


@when("a valid purchase.submitted is published to fennel.events twice")
def publish_twice(context):
    message = messages.purchase_submitted()
    body = json.dumps(message)
    publish(context, "purchase.submitted", body)
    publish(context, "purchase.submitted", body)
    context.purchase = decode(PurchaseSubmitted, message["data"])


@when(
    "a purchase.submitted with the same purchase_id and other lines is published to fennel.events"
)
def publish_other_lines(context):
    message = messages.purchase_submitted_with_other_lines(context.purchase_id)
    other = decode(PurchaseSubmitted, message["data"])
    if sorted(shops_of(other).items()) == sorted(shops_of(context.purchase).items()):
        raise AssertionError("the second purchase.submitted has the first's lines")
    publish(context, "purchase.submitted", json.dumps(message))


@then(
    "exactly two order.accepted for each shop of the purchase.submitted carry its purchase_id"
)
@then(
    "exactly two order.accepted for each shop of the first purchase.submitted carry its purchase_id"
)
def two_per_shop(context):
    shops = shops_of(context.purchase)
    received = expect_exactly(
        context.queues["order.accepted"],
        carries(context.purchase.purchase_id),
        2 * len(shops),
        "order.accepted with the purchase_id",
    )
    by_shop: dict[str, list[broker.Message]] = {}
    for message in received:
        by_shop.setdefault(accepted_data(message).shop_id, []).append(message)
    counts = {shop: len(found) for shop, found in by_shop.items()}
    if counts != {shop: 2 for shop in shops}:
        raise AssertionError(
            f"the order.accepted per shop are {counts}, want two for each of {sorted(shops)}"
        )
    context.accepted = received
    context.accepted_by_shop = by_shop


@then(
    "the two for each shop carry the same order_id, accepted_at, occurred_at and lines, "
    "and envelope ids of their own"
)
def two_the_same(context):
    for shop, (first, second) in context.accepted_by_shop.items():
        a, b = decode_json(Envelope, first.body), decode_json(Envelope, second.body)
        da, db = accepted_data(first), accepted_data(second)
        for field, x, y in [
            ("order_id", da.order_id, db.order_id),
            ("accepted_at", da.accepted_at, db.accepted_at),
            ("occurred_at", a.occurred_at, b.occurred_at),
            (
                "lines",
                sorted((line.sku_id, line.quantity) for line in da.lines),
                sorted((line.sku_id, line.quantity) for line in db.lines),
            ),
        ]:
            if x != y:
                raise AssertionError(
                    f"the two order.accepted of {shop} differ in {field}: {x} and {y}"
                )
        if a.id == b.id:
            raise AssertionError(
                f"the two order.accepted of {shop} share the envelope id {a.id}"
            )


@then(
    "each of them carries the SKU ids and quantities of its shop's lines in the first purchase.submitted"
)
def first_lines(context):
    shops = shops_of(context.purchase)
    for message in context.accepted:
        data = accepted_data(message)
        lines = sorted((line.sku_id, line.quantity) for line in data.lines)
        if lines != sorted(shops[data.shop_id]):
            raise AssertionError(
                f"the lines of {data.shop_id} are {lines}, want the first's, {sorted(shops[data.shop_id])}"
            )


@then("order publishes an order.accepted for each shop of a new Purchase")
def order_works(context):
    queue = broker.TestQueue(
        scenario.amqp(context), settings.EVENTS_EXCHANGE, "order.accepted"
    )
    one_per_shop(queue, publish_purchase(context))


# The demo flow (features/demo-flow.feature).


@then("exactly one order.accepted for each of the two shops carries that purchase_id")
def accepted_per_added_shop(context):
    reply = context.replies["checkout"]
    checks.status(reply, 202)
    purchase_id = reply.decode(CheckoutAccepted).purchase_id
    shops = sorted(shop_id for _, shop_id, _ in services.shop_lines(context.added))
    received = expect_exactly(
        context.queues["order.accepted"],
        carries(purchase_id),
        len(shops),
        "order.accepted with the purchase_id",
    )
    got = sorted(accepted_data(m).shop_id for m in received)
    if got != shops:
        raise AssertionError(
            f"the order.accepted are for the shops {got}, want one for each of {shops}"
        )
    context.accepted = received


@then("each carries the SKU ids and quantities the client added for its shop")
def accepted_added_lines(context):
    for message in context.accepted:
        data = accepted_data(message)
        got = sorted((line.sku_id, line.quantity) for line in data.lines)
        want = [
            (sku_id, quantity)
            for sku_id, shop_id, quantity in services.shop_lines(context.added)
            if shop_id == data.shop_id
        ]
        if got != want:
            raise AssertionError(f"the lines of {data.shop_id} are {got}, want {want}")


# Messages order cannot handle (Outcome 8 and 9).


@then(
    "no order.accepted carries its purchase_id, before the order.accepted of a valid purchase.submitted published after it"
)
def nothing_published(context):
    # order handles one message at a time, so anything it published for the
    # message of another type would reach the queue before the order.accepted
    # of a message published after it.
    control = publish_purchase(context)
    expect_none_before(
        context.queues["order.accepted"],
        carries(context.purchase_id),
        carries(control.purchase_id),
        "an order.accepted with the purchase_id of the message of another type",
        "an order.accepted of the valid purchase.submitted",
    )


@given(
    "a test queue that refuses every message, bound to fennel.events with routing key order.accepted"
)
def refusing_queue(context):
    # A queue at its length limit that rejects a publish makes the broker nack
    # it, so every publish of order.accepted fails. The queue goes with the
    # scenario's connection.
    broker.TestQueue(
        scenario.amqp(context),
        settings.EVENTS_EXCHANGE,
        "order.accepted",
        arguments={"x-max-length": 0, "x-overflow": "reject-publish"},
    )


@when("a valid purchase.submitted is published to fennel.events")
def publish_valid(context):
    context.purchase = publish_purchase(context)
    context.purchase_id = context.purchase.purchase_id


@then(
    "the purchase.submitted reaches order.purchase.submitted.dead-letter at its delivery limit"
)
def dead_lettered_at_limit(context):
    queue = broker.DeadLetterQueue(scenario.amqp(context), "order.purchase.submitted")

    def ours(message: broker.Message) -> bool:
        # The queue also holds the messages of other scenarios that order
        # could not handle, some of them a purchase.submitted that is not
        # valid, and none of them is this scenario's.
        try:
            envelope = decode_json(Envelope, message.body)
            if envelope.type != "purchase.submitted":
                return False
            purchase = decode(PurchaseSubmitted, envelope.data)
        except AssertionError:
            return False
        return purchase.purchase_id == context.purchase_id

    found = wait_for(queue, ours, "the purchase.submitted")
    reason = found.x_death_reason()
    if reason != "delivery_limit":
        raise AssertionError(
            f"the broker dead-lettered the purchase.submitted for {reason!r}, want delivery_limit"
        )


# order containers of a scenario's own (Outcome 12).


@given("an order container of the scenario's own, on a Postgres of the scenario's own")
def order_own_db(context):
    db = services.start_postgres(context, "order")
    services.start(
        context,
        "order",
        services.secret(),
        broker_host=settings.NO_BROKER_HOSTS["order"],
        env={"FENNEL_ORDER_DSN": db.dsn()},
    )


# An outage of order's database (task 025).

QUEUE = "order.purchase.submitted"
# How many purchase.submitted the scenario publishes during the outage.
OUTAGE_PURCHASES = 2
# What the line that starts a wait for the database says, at warning level.
WAIT_MESSAGE = "waits for the database"
# How many purchase.submitted the SIGTERM scenario publishes once its
# container waits for its database.
SIGTERM_BACKLOG = 6


def waiting_for(log: str, purchase_ids: list[str]) -> str | None:
    """The purchase_id of the first warning in LOG that starts a wait for the
    database, among PURCHASE_IDS, or None when there is none."""
    if not purchase_ids:
        raise AssertionError("no purchase_id to look for")
    for line in log.splitlines():
        if "[warning]" not in line or WAIT_MESSAGE not in line:
            continue
        for purchase_id in purchase_ids:
            if f"purchase_id={purchase_id}" in line:
                return purchase_id
    return None


def restore_order() -> None:
    """Starts order-db again, and waits until order is healthy on it. order
    turns unhealthy while its database is down, and docker compose up --wait
    fails at once on an unhealthy container, so the step polls its health
    instead. The timeout covers order's reconnect to its database."""
    docker.restore("order-db")
    container = docker.container_of("order")
    status = poll(
        lambda: docker.health(container),
        lambda s: s == "healthy",
        settings.DB_RECONNECT_TIMEOUT,
    )
    if status != "healthy":
        raise AssertionError(
            f"order is {status} {settings.DB_RECONNECT_TIMEOUT:g} seconds after its database "
            f"started again"
        )


@when("order's database stops")
def order_db_stops(context):
    # The cleanup comes first, so the database starts again even when the
    # scenario fails, and order is healthy before the next scenario.
    context.add_cleanup(restore_order)
    docker.run(["docker", "stop", docker.container_of("order-db")], check=True)


@when("several valid purchase.submitted are published to fennel.events")
def publish_during_outage(context):
    context.purchases = []
    context.bodies = []
    for _ in range(OUTAGE_PURCHASES):
        message = messages.purchase_submitted()
        body = json.dumps(message)
        publish(context, "purchase.submitted", body)
        context.purchases.append(decode(PurchaseSubmitted, message["data"]))
        context.bodies.append(body)


@when("order logs that it waits for its database, with one of them in hand")
def order_waits(context):
    ids = [p.purchase_id for p in context.purchases]
    held = poll(
        lambda: waiting_for(docker.compose_logs("order"), ids),
        lambda found: found is not None,
        settings.EVENT_TIMEOUT,
    )
    if held is None:
        raise AssertionError(
            f"order's log holds no warning that it waits for its database, with one of the "
            f"purchase_ids {ids}, after {settings.EVENT_TIMEOUT:g} seconds"
        )
    # The outage goes on past several of order's checks.
    time.sleep(settings.ORDER_DB_OUTAGE)


@when("order's database starts again")
def order_db_starts(context):
    docker.restore("order-db")


@then(
    "exactly one order.accepted for each shop of each of those purchase.submitted "
    "reaches the test queue"
)
def accepted_per_shop_of_each(context):
    one_per_shop_of_each(
        context.queues["order.accepted"],
        context.purchases,
        timeout=settings.DB_RECONNECT_TIMEOUT,
    )


@then(
    "none of those purchase.submitted reaches order.purchase.submitted.dead-letter, "
    "before a purchase.submitted that is not valid published after them"
)
def none_dead_lettered(context):
    # The control has no lines, so order dead-letters it at once. Each of
    # those purchase.submitted has its order.accepted, so any of them the
    # broker dead-lettered would reach the dead-letter queue before the
    # control.
    control = messages.purchase_submitted()
    del control["data"]["lines"]
    control_body = json.dumps(control)
    publish(context, "purchase.submitted", control_body)
    expect_none_before(
        broker.DeadLetterQueue(scenario.amqp(context), QUEUE),
        lambda m: m.body.decode(errors="replace") in context.bodies,
        lambda m: m.body.decode(errors="replace") == control_body,
        "a purchase.submitted published during the outage",
        "the purchase.submitted with no lines",
    )


@given(
    "an order container of the scenario's own, on a Postgres of the scenario's own, "
    "consuming order.purchase.submitted"
)
def order_own_db_consuming(context):
    db = services.start_postgres(context, "order")
    container = services.start(
        context,
        "order",
        settings.BROKER_PASSWORDS["order"],
        env={"FENNEL_ORDER_DSN": db.dsn()},
    )
    services.await_consumer(container, QUEUE)


@when(
    "purchase.submitted messages are published to fennel.events until the container waits "
    "for its database, and more after it does"
)
def publish_until_waiting(context):
    # The broker hands the messages on the queue to the container and the
    # run's order in turn, so the container takes one of the first few. The
    # container's own log shows which it holds. The broker hands the
    # container some of the messages published after, which it holds unacked
    # behind the one in hand, as it would in an outage with a backlog.
    name = context.container.name
    context.purchases = []
    held = None
    deadline = time.monotonic() + settings.EVENT_TIMEOUT
    while held is None and time.monotonic() < deadline:
        context.purchases.append(publish_purchase(context))
        held = poll(
            lambda: waiting_for(
                docker.logs(name), [p.purchase_id for p in context.purchases]
            ),
            lambda found: found is not None,
            settings.SETTLE_WINDOW,
        )
    if held is None:
        raise AssertionError(
            f"the container's log holds no warning that it waits for its database after "
            f"{settings.EVENT_TIMEOUT:g} seconds; log: {docker.logs(name)[-1000:]}"
        )
    context.held = next(p for p in context.purchases if p.purchase_id == held)
    for _ in range(SIGTERM_BACKLOG):
        context.purchases.append(publish_purchase(context))


@then(
    "the run's order publishes an order.accepted for each shop of the purchase.submitted "
    "the container held"
)
def run_order_takes_it(context):
    # The container never acked the message, so the run's order can take it
    # only once it is back on order.purchase.submitted.
    one_per_shop(context.queues["order.accepted"], context.held)
