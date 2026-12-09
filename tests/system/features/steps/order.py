"""Steps about order: its database, its containers, and how it consumes
purchase.submitted and publishes order.accepted."""

import json
import os
import time
import uuid
from collections import Counter
from datetime import UTC, datetime

from behave import given, then, when

from support import broker, checks, config, docker, http, scenario, settings
from support.events import CheckoutAccepted, Envelope, Health, OrderAccepted
from support.payload import decode, decode_json
from support.settings import SETTLE_WINDOW
from support.watch import expect_exactly, expect_none_before, poll, wait_for

QUEUE = "order.purchase.submitted"
# The fixed lines order puts on the Order of each shop of cart's fixed
# Purchase.
SHOP_LINES = {
    "shop_42": [{"sku_id": "019df244-fa20-72b6-a1cf-300ff7354d1d", "quantity": 1}],
    "shop_7": [{"sku_id": "019dfdbc-4f70-7952-bc65-165ee40433e7", "quantity": 2}],
}
ORDER_AMQP_URL = f"amqp://order:{settings.BROKER_PASSWORDS['order']}@rabbitmq:5672"


def uuidv7() -> str:
    """A fresh lowercase UUIDv7."""
    b = bytearray(int(time.time() * 1000).to_bytes(6, "big") + os.urandom(10))
    b[6] = (b[6] & 0x0F) | 0x70
    b[8] = (b[8] & 0x3F) | 0x80
    h = b.hex()
    return f"{h[:8]}-{h[8:12]}-{h[12:16]}-{h[16:20]}-{h[20:]}"


def valid_message(event_id: str, purchase_id: str) -> str:
    return json.dumps(
        {
            "id": event_id,
            "type": "purchase.submitted",
            "occurred_at": datetime.now(UTC).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "version": 1,
            "data": {"purchase_id": purchase_id, "lines": []},
        }
    )


def publish(context, body: str) -> None:
    broker.publish(
        scenario.amqp(context), settings.EVENTS_EXCHANGE, "purchase.submitted", body
    )


def accepted_data(message: broker.Message) -> OrderAccepted:
    return decode(OrderAccepted, decode_json(Envelope, message.body).data)


def carries(purchase_id: str):
    """Matches an order.accepted whose data.purchase_id is PURCHASE_ID. A
    message that is not an order.accepted envelope matches nothing."""
    if not purchase_id:
        raise AssertionError("no purchase_id to match")

    def match(message: broker.Message) -> bool:
        if message.routing_key != "order.accepted":
            return False
        return accepted_data(message).purchase_id == purchase_id

    return match


def order_ip() -> str:
    return docker.ip_on_network(docker.container_of("order"))


@given("order holds one consumer on order.purchase.submitted")
def order_consumer_ready(context):
    # order connects in the background, and the management API lists a
    # consumer a few seconds after it subscribes.
    ip = order_ip()
    n = poll(lambda: broker.consumers_from(QUEUE, ip), lambda n: n == 1, 30)
    if n != 1:
        raise AssertionError(
            f"order holds {n} consumers on {QUEUE} after 30 seconds, want 1"
        )


@then("order holds exactly one consumer on order.purchase.submitted")
def order_one_consumer(context):
    n = broker.consumers_from(QUEUE, order_ip())
    if n != 1:
        raise AssertionError(f"order holds {n} consumers on {QUEUE}, want 1")


@when("a valid purchase.submitted with a new purchase_id is published to fennel.events")
def publish_valid(context):
    context.purchase_id = uuidv7()
    context.event_id = uuidv7()
    context.published_at = time.time()
    publish(context, valid_message(context.event_id, context.purchase_id))


@then("exactly two order.accepted with that purchase_id reach the test queue")
def two_accepted(context):
    # order publishes both before the broker confirms either, so a third
    # would come with the two.
    context.accepted = expect_exactly(
        context.queues["order.accepted"],
        carries(context.purchase_id),
        2,
        "order.accepted with the purchase_id",
    )


def datas(context) -> list[OrderAccepted]:
    return [accepted_data(m) for m in context.accepted]


@then("the two are for shop_42 and shop_7")
def two_shops(context):
    shops = sorted(d.shop_id for d in datas(context))
    if shops != ["shop_42", "shop_7"]:
        raise AssertionError(f"the shops are {shops}, want shop_42 and shop_7")


@then("each carries the purchase_id")
def each_purchase_id(context):
    for d in datas(context):
        if d.purchase_id != context.purchase_id:
            raise AssertionError(
                f"data.purchase_id is {d.purchase_id}, want {context.purchase_id}"
            )


@then("their order_ids are distinct lowercase UUIDv7s")
def order_ids(context):
    ids = [d.order_id for d in datas(context)]
    if len(set(ids)) != 2:
        raise AssertionError(f"the order_ids {ids} are not distinct")
    for i in ids:
        checks.uuidv7(i, "an order_id")


@then("each carries the fixed lines of its shop")
def fixed_lines(context):
    for message in context.accepted:
        data = decode_json(Envelope, message.body).data
        shop = accepted_data(message).shop_id
        if data["lines"] != SHOP_LINES[shop]:
            raise AssertionError(
                f"{shop}'s lines are {data['lines']}, want {SHOP_LINES[shop]}"
            )


@then("each one's data holds every field the order.accepted schema requires")
def schema_fields(context):
    # Decoding through OrderAccepted fails on a missing field or a value of
    # another type. The schema also asks for at least one line, each with a
    # quantity of at least 1.
    for d in datas(context):
        if not d.lines or any(line.quantity < 1 for line in d.lines):
            raise AssertionError(
                f"the lines are {d.lines}, want at least one, each with a quantity of at least 1"
            )


@then(
    "each envelope holds exactly id, type, occurred_at, version and data, of type order.accepted, version 1, "
    "with distinct ids, accepted at or after the publish"
)
def accepted_envelopes(context):
    ids = []
    for message in context.accepted:
        raw = message.json()
        if sorted(raw) != ["data", "id", "occurred_at", "type", "version"]:
            raise AssertionError(f"the envelope's fields are {sorted(raw)}")
        envelope = decode_json(Envelope, message.body)
        checks.uuidv7(envelope.id, "the envelope id")
        if envelope.type != "order.accepted" or envelope.version != 1:
            raise AssertionError(
                f"type {envelope.type!r} and version {envelope.version!r}"
            )
        checks.timestamp(envelope.occurred_at, "occurred_at")
        accepted = checks.timestamp(accepted_data(message).accepted_at, "accepted_at")
        # Whole seconds, so a timestamp order writes in whole seconds still
        # compares as no earlier than the publish.
        if int(accepted) < int(context.published_at):
            raise AssertionError(
                f"accepted_at {accepted_data(message).accepted_at} is before the publish at {context.published_at:.3f}"
            )
        ids.append(envelope.id)
    if len(set(ids)) != 2:
        raise AssertionError(f"the envelope ids {ids} are not distinct")


@then(
    "each is persistent JSON of type order.accepted, with the envelope id as its message id"
)
def accepted_properties(context):
    for message in context.accepted:
        envelope = decode_json(Envelope, message.body)
        p = message.properties
        got = (p.delivery_mode, p.content_type, p.type, p.message_id)
        want = (2, "application/json", "order.accepted", envelope.id)
        if got != want:
            raise AssertionError(
                f"delivery_mode, content_type, type and message_id are {got}, want {want}"
            )


@then("each went to fennel.events with routing key order.accepted")
def accepted_route(context):
    for m in context.accepted:
        if (m.exchange, m.routing_key) != (settings.EVENTS_EXCHANGE, "order.accepted"):
            raise AssertionError(
                f"a message went to {m.exchange!r} with {m.routing_key!r}"
            )


def order_log_lines(*texts: str) -> list[str]:
    """The lines of the Compose order's log that hold every one of TEXTS."""
    for text in texts:
        if not text:
            raise AssertionError("no text to look for in order's log")
    return [
        line
        for line in docker.compose_logs("order").splitlines()
        if all(t in line for t in texts)
    ]


@then(
    "order's log holds exactly one line naming the purchase_id, at info level, with the event's id and type"
)
def logged_valid(context):
    # The two order.accepted reached the test queue, so order has handled the
    # message; the settle window lets a second line show.
    time.sleep(SETTLE_WINDOW)
    naming = order_log_lines(context.purchase_id)
    full = order_log_lines(
        "[info]", context.event_id, "purchase.submitted", context.purchase_id
    )
    if len(naming) != 1 or len(full) != 1:
        raise AssertionError(
            f"{len(naming)} lines name the purchase_id, {len(full)} of them at info level with the id and type; want 1 and 1: {naming}"
        )


@when(
    "a message that is not JSON is published to fennel.events with routing key purchase.submitted"
)
def publish_not_json(context):
    context.marker = f"not-json-{uuid.uuid4()}"
    context.bad_body = f"not json {context.marker}"
    publish(context, context.bad_body)


@when(
    "a message of another type, with a new purchase_id, is published to fennel.events with routing key purchase.submitted"
)
def publish_other_type(context):
    context.purchase_id = uuidv7()
    context.marker = context.purchase_id
    context.bad_body = json.dumps(
        {
            "id": uuidv7(),
            "type": "purchase.cancelled",
            "version": 1,
            "data": {"purchase_id": context.purchase_id},
        }
    )
    publish(context, context.bad_body)


@then(
    "the message reaches the test queue within {seconds:d} seconds, dead-lettered with routing key {key}"
)
def dead_lettered(context, seconds, key):
    queue = context.queues[key]
    message = wait_for(
        queue,
        lambda m: m.body.decode(errors="replace") == context.bad_body,
        "the message",
        timeout=seconds,
    )
    if message.routing_key != key:
        raise AssertionError(
            f"the message was dead-lettered with routing key {message.routing_key!r}, want {key!r}"
        )


@then(
    "order's log holds exactly one line naming the message's marker, at warning level"
)
def logged_warning(context):
    time.sleep(SETTLE_WINDOW)
    naming = order_log_lines(context.marker)
    warning = order_log_lines("[warning]", context.marker)
    if len(naming) != 1 or len(warning) != 1:
        raise AssertionError(
            f"{len(naming)} lines hold the marker, {len(warning)} of them at warning level; want 1 and 1: {naming}"
        )


@then(
    "no order.accepted carries its purchase_id, before the two of a valid message published after it"
)
def nothing_published(context):
    # order handles one message at a time, and publishes before it rejects, so
    # anything it published for the message would reach the queue before the
    # order.accepted of a message published after it.
    bad = context.purchase_id
    control_id = uuidv7()
    publish(context, valid_message(uuidv7(), control_id))
    expect_none_before(
        context.queues["order.accepted"],
        carries(bad),
        carries(control_id),
        "an order.accepted with the purchase_id of the message of another type",
        "an order.accepted of the valid message",
    )


@given(
    "a test queue that refuses every message, bound to fennel.events with routing key order.accepted"
)
def refusing_queue(context):
    # A queue at its length limit that rejects a publish makes the broker nack
    # it, so order's publish of order.accepted fails.
    queue = broker.TestQueue(
        scenario.amqp(context),
        settings.EVENTS_EXCHANGE,
        "order.accepted",
        arguments={"x-max-length": 0, "x-overflow": "reject-publish"},
    )
    context.refusing = queue


@then(
    "order's log names the purchase_id on at least {count:d} lines within {seconds:d} seconds, since the broker delivers the message again"
)
def delivered_again(context, count, seconds):
    lines = poll(
        lambda: order_log_lines("[info]", context.purchase_id),
        lambda found: len(found) >= count,
        seconds,
    )
    if len(lines) < count:
        raise AssertionError(
            f"order's log names the purchase_id on {len(lines)} lines after {seconds} seconds, want at least {count}"
        )


@when("the test queue that refuses every message is deleted")
def delete_refusing(context):
    scenario.amqp(context).queue_delete(queue=context.refusing.queue)


@then(
    "within {seconds:d} seconds, an order.accepted for shop_42 and one for shop_7 carry that purchase_id"
)
def accepted_for_checkout(context, seconds):
    purchase_id = context.replies["checkout"][-1].decode(CheckoutAccepted).purchase_id
    queue = context.queues["order.accepted"]
    match = carries(purchase_id)
    shops: set[str] = set()
    deadline = time.monotonic() + seconds
    while shops != {"shop_42", "shop_7"} and time.monotonic() < deadline:
        message = queue.next(deadline - time.monotonic())
        if message is not None and match(message):
            shops.add(accepted_data(message).shop_id)
    # cart's purchase_id is fixed, so other order.accepted may carry it too;
    # the scenario asks for at least one for each shop.
    if not {"shop_42", "shop_7"} <= shops:
        raise AssertionError(
            f"within {seconds} seconds, {queue.name} received order.accepted with the purchase_id for {sorted(shops)} only"
        )


# order containers of a scenario's own.


def start_order(context, dsn: str, amqp_url: str) -> None:
    env = {"FENNEL_ORDER_DSN": dsn, "FENNEL_ORDER_AMQP_URL": amqp_url}
    name = context.containers.start(
        settings.image("order"), "order", env, network=settings.run_network()
    )
    context.container = name
    context.container_started = docker.inspect(name, "{{.State.StartedAt}}")
    context.amqp_password = docker.url_password(amqp_url)


def container_health(context) -> http.Reply:
    return http.call("GET", f"http://{context.container}:4001/healthz", timeout=5)


@given(
    "an order container on the stack's network whose AMQP URL names a host at which nothing listens"
)
def order_no_broker(context):
    # order-db is on the run's network, and listens on 5432 only.
    start_order(
        context,
        settings.ORDER_DSN,
        f"amqp://order:{settings.BROKER_PASSWORDS['order']}@order-db:5672",
    )


@given(
    "an order container on the stack's network with the AMQP URL compose.yaml gives order"
)
def order_compose_broker(context):
    tree = config.tree_config()
    start_order(
        context,
        config.environment(tree, "order", "FENNEL_ORDER_DSN"),
        config.environment(tree, "order", "FENNEL_ORDER_AMQP_URL"),
    )


@given("the container's health replies 200 within {seconds:d} seconds")
def container_healthy(context, seconds):
    reply = poll(lambda: container_health(context), lambda r: r.status == 200, seconds)
    if reply.status != 200:
        raise AssertionError(
            f"no 200 within {seconds} seconds; {reply.describe()}; log: {docker.logs(context.container)[-1000:]}"
        )


@when("{seconds:d} seconds pass")
def seconds_pass(context, seconds):
    time.sleep(seconds)


@then('the container\'s log holds "{text}" on exactly one line')
def one_line(context, text):
    n = sum(1 for line in docker.logs(context.container).splitlines() if text in line)
    if n != 1:
        raise AssertionError(f"{n} lines of the container's log hold {text!r}, want 1")


@then("the container still runs, and has not restarted")
def still_runs(context):
    state = docker.inspect(context.container, "{{.State.Running}} {{.RestartCount}}")
    if state != "true 0":
        raise AssertionError(
            f"the container's running state and restart count are {state!r}"
        )


@then("order's log does not hold its AMQP password")
def compose_log_clean(context):
    log = docker.compose_logs("order")
    checks.absent(
        settings.BROKER_PASSWORDS["order"],
        log,
        "order's log",
        control="connected to the broker",
    )


@when("the broker closes both of the container's connections")
def close_both(context):
    ip = docker.ip_on_network(context.container)
    names = poll(lambda: broker.connections_from(ip), lambda n: len(n) == 2, 30)
    if len(names) != 2:
        raise AssertionError(
            f"the container holds {len(names)} connections after 30 seconds, want 2: {names}"
        )
    context.first_connections = names
    for name in names:
        broker.close_connection(name)


@then("the container opens two new connections within {seconds:d} seconds")
def two_new(context, seconds):
    ip = docker.ip_on_network(context.container)

    def new():
        return [
            n for n in broker.connections_from(ip) if n not in context.first_connections
        ]

    names = poll(new, lambda n: len(n) == 2, seconds)
    if len(names) != 2:
        raise AssertionError(
            f"the container holds {len(names)} new connections after {seconds} seconds, want 2"
        )


@when(
    "{count:d} valid purchase.submitted with new purchase_ids are published to fennel.events"
)
def publish_several(context, count):
    # The container and the Compose order both consume the queue, and the
    # broker hands its messages to them in turn, so the scenario publishes
    # several and follows the ones the container logs.
    context.purchase_ids = [uuidv7() for _ in range(count)]
    for purchase_id in context.purchase_ids:
        publish(context, valid_message(uuidv7(), purchase_id))


@then(
    "the container consumed at least one of them, and two order.accepted carry each it consumed"
)
def container_consumed(context):
    queue = context.queues["order.accepted"]
    ids = set(context.purchase_ids)

    def ours(message: broker.Message) -> bool:
        return (
            message.routing_key == "order.accepted"
            and accepted_data(message).purchase_id in ids
        )

    received = expect_exactly(
        queue, ours, 2 * len(ids), "order.accepted for the published messages"
    )
    counts = Counter(accepted_data(message).purchase_id for message in received)
    log = docker.logs(context.container)
    consumed = [
        pid
        for pid in context.purchase_ids
        if sum(1 for line in log.splitlines() if "[info]" in line and pid in line) == 1
    ]
    if not consumed:
        raise AssertionError(f"the container consumed none of the {len(ids)} messages")
    for pid in consumed:
        if counts[pid] != 2:
            raise AssertionError(
                f"the container consumed {pid}, and {counts[pid]} order.accepted carry it, want 2"
            )


# order on a Postgres of the scenario's own (task 008).


@given("an order container on the stack's network, on a Postgres of the scenario's own")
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
    # The entrypoint's first server listens on the socket only, so a ready TCP
    # connection means the real server is up.
    ready = poll(
        lambda: docker.run(
            [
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
        ),
        lambda r: r.code == 0,
        60,
    )
    if ready.code != 0:
        raise AssertionError(
            f"the scenario's Postgres did not become ready: {docker.logs(db)[-500:]}"
        )
    start_order(
        context,
        f"postgres://order:order@{db}:5432/order",
        f"amqp://order:{settings.BROKER_PASSWORDS['order']}@127.0.0.1:1",
    )


@when("the scenario's Postgres stops")
def db_stops(context):
    docker.run(["docker", "stop", context.db], check=True)


@when("the scenario's Postgres starts again")
def db_starts(context):
    docker.run(["docker", "start", context.db], check=True)


@then(
    "within {seconds:d} seconds the container's health replies {status:d} with exactly {body}, as JSON"
)
def health_reply(context, seconds, status, body):
    reply = poll(
        lambda: container_health(context), lambda r: r.status == status, seconds
    )
    checks.status(reply, status)
    checks.json_media_type(reply)
    if reply.text != body:
        raise AssertionError(f"the body is {reply.text!r}, want {body!r}")
    decode_json(Health, reply.text)


@then("order's healthcheck {outcome} in the container")
def healthcheck_in_container(context, outcome):
    command = config.healthcheck_command(config.run_config(), "order")
    result = docker.run(["docker", "exec", context.container] + command, timeout=30)
    if outcome == "fails" and result.code == 0:
        raise AssertionError("order's healthcheck exits 0 while the database is down")
    if outcome == "passes" and result.code != 0:
        raise AssertionError(
            f"order's healthcheck exits {result.code} once the database is back: {result.output[-300:]}"
        )
    if outcome not in ("fails", "passes"):
        raise AssertionError(f"no such outcome: {outcome}")


@when(
    "the order image runs for up to {seconds:d} seconds with a database URL at which nothing listens"
)
def no_database(context, seconds):
    env = {
        "FENNEL_ORDER_DSN": "postgres://order:order@127.0.0.1:1/order",
        "FENNEL_ORDER_AMQP_URL": f"amqp://order:{settings.BROKER_PASSWORDS['order']}@127.0.0.1:1",
    }
    context.run_result = context.containers.run_to_exit(
        settings.image("order"), "order-no-db", env, seconds
    )
    context.run_seconds = seconds


@then("the order database holds schema_migrations and no other table in public")
def order_tables(context):
    result = docker.compose(
        "exec",
        "-T",
        "order-db",
        "psql",
        "-U",
        "order",
        "-d",
        "order",
        "-Atc",
        "SELECT tablename FROM pg_tables WHERE schemaname = 'public' ORDER BY tablename",
        check=True,
        merge=False,
    )
    tables = result.output.replace("\r", "").split()
    if tables != ["schema_migrations"]:
        raise AssertionError(f"public holds {tables}, want only schema_migrations")
