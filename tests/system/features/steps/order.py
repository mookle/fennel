"""Steps about order: how it turns a Purchase into one order.accepted for each
shop, and its containers."""

import json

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
    queue: broker.TestQueue, purchase: PurchaseSubmitted
) -> list[broker.Message]:
    """Reads exactly one order.accepted with the purchase_id of PURCHASE for
    each of its shops off QUEUE, and returns them."""
    shops = shops_of(purchase)
    received = expect_exactly(
        queue,
        carries(purchase.purchase_id),
        len(shops),
        "order.accepted with the purchase_id",
    )
    got = sorted(accepted_data(m).shop_id for m in received)
    if got != sorted(shops):
        raise AssertionError(
            f"the order.accepted are for the shops {got}, want one for each of {sorted(shops)}"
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
    db = context.containers.start(
        "postgres:18",
        "order-db",
        {
            "POSTGRES_DB": "order",
            "POSTGRES_USER": "order",
            "POSTGRES_PASSWORD": "order",
        },
        network=settings.run_network(),
    )
    context.db = db
    postgres_ready(db)
    services.start(
        context,
        "order",
        services.secret(),
        broker_host=settings.NO_BROKER_HOSTS["order"],
        env={"FENNEL_ORDER_DSN": f"postgres://order:order@{db}:5432/order"},
    )


def postgres_ready(db: str) -> None:
    """Waits until the Postgres DB accepts connections over TCP. The image's
    first server listens on its socket only, so a TCP connection means the
    real server is up."""
    probe = [
        "docker",
        "exec",
        db,
        "pg_isready",
        "-h",
        "127.0.0.1",
        "-U",
        "order",
        "-d",
        "order",
    ]
    ready = poll(
        lambda: docker.run(probe), lambda r: r.code == 0, settings.START_TIMEOUT
    )
    if ready.code != 0:
        raise AssertionError(
            f"the scenario's Postgres did not accept connections: {docker.logs(db)[-500:]}"
        )


@when("the scenario's Postgres stops")
def db_stops(context):
    docker.run(["docker", "stop", context.db], check=True)


@when("the scenario's Postgres starts again")
def db_starts(context):
    docker.run(["docker", "start", context.db], check=True)
    postgres_ready(context.db)
