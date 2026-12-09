"""Steps about product: its batch read, its containers, and how it consumes
order.accepted."""

import json
import time
import uuid

from behave import given, then, when

from support import broker, checks, config, docker, http, scenario, settings
from support.settings import SETTLE_WINDOW
from support.watch import poll, wait_for

BATCH_ROUTE = "/v1/skus:batchGet"
QUEUE = "product.order.accepted"
# A lowercase hyphenated UUID that is not an id in the SkuBatch example.
ONE_ID = "5b6c7d8e-9f0a-4b1c-8d2e-3f4a5b6c7d8e"
# The token of the caller that the scenarios' own product containers accept.
CONTAINER_TOKEN = "acceptance-011-token"


def example_ids() -> set[str]:
    batch = config.example("product.openapi.yaml", "SkuBatch")
    return {item["sku_id"] for item in batch["items"]} | set(batch["missing"])


def distinct_ids(n: int) -> list[str]:
    taken = example_ids()
    ids: list[str] = []
    while len(ids) < n:
        candidate = str(uuid.uuid4())
        if candidate not in taken and candidate not in ids:
            ids.append(candidate)
    return ids


IDS = {
    "one SKU id that the example lacks": lambda: [ONE_ID],
    "100 distinct SKU ids the example lacks": lambda: distinct_ids(100),
    "101 distinct SKU ids": lambda: distinct_ids(101),
    "100 copies of one SKU id": lambda: [ONE_ID] * 100,
    "101 copies of one SKU id": lambda: [ONE_ID] * 101,
    "no SKU ids": list,
    "one SKU id and one value that is not a UUID": lambda: [ONE_ID, "not-a-uuid"],
}
TOKENS = {
    "with the dev token": settings.PRODUCT_DEV_TOKEN,
    "with no token": None,
    "with a token product is not configured with": "not-a-configured-token",
}


def batch_url(ids: list[str], base: str = settings.PRODUCT_URL) -> str:
    if ONE_ID in example_ids():
        raise AssertionError(
            f"{ONE_ID} is an id in the SkuBatch example; the scenarios need one it lacks"
        )
    query = "&".join(f"sku_ids={i}" for i in ids)
    return f"{base}{BATCH_ROUTE}" + (f"?{query}" if query else "")


@given("product answers requests")
def product_answers(context):
    url = settings.PRODUCT_URL + "/v1/products"
    reply = poll(
        lambda: http.call("GET", url, token=settings.PRODUCT_DEV_TOKEN),
        lambda r: r.status != 0,
        90,
    )
    if reply.status == 0:
        raise AssertionError(f"product did not answer within 90 seconds: {reply.text}")


@when("a caller {token} asks product to resolve {ids}")
def resolve(context, token, ids):
    values = IDS[ids]()
    context.reply = http.call("GET", batch_url(values), token=TOKENS[token])


@then("the reply's body is the SkuBatch example")
def body_is_example(context):
    want = config.example("product.openapi.yaml", "SkuBatch")
    got = context.reply.json()
    if got != want:
        raise AssertionError(
            f"the body differs from the SkuBatch example\n got:  {json.dumps(got, sort_keys=True)}\n"
            f" want: {json.dumps(want, sort_keys=True)}"
        )


@then("the reply asks for a bearer token")
def asks_bearer(context):
    # The scheme must be Bearer; parameters such as realm are allowed.
    value = context.reply.header("WWW-Authenticate")
    if value != "Bearer" and not value.startswith("Bearer "):
        raise AssertionError(f"WWW-Authenticate is {value!r}, want Bearer")


@when("a caller with the dev token posts to product's batch route")
def post_batch(context):
    context.reply = http.call(
        "POST", settings.PRODUCT_URL + BATCH_ROUTE, token=settings.PRODUCT_DEV_TOKEN
    )


@when("a caller with the dev token lists product's products")
def list_products(context):
    context.reply = http.call(
        "GET", settings.PRODUCT_URL + "/v1/products", token=settings.PRODUCT_DEV_TOKEN
    )


# Consuming order.accepted (task 011).


def product_ip() -> str:
    return docker.ip_on_network(docker.container_of("product"))


@given("product holds one consumer on product.order.accepted")
def product_consumer_ready(context):
    # product connects in the background, and the management API lists a
    # consumer a few seconds after it subscribes.
    ip = product_ip()
    n = poll(lambda: broker.consumers_from(QUEUE, ip), lambda n: n == 1, 30)
    if n != 1:
        raise AssertionError(
            f"product holds {n} consumers on {QUEUE} after 30 seconds, want 1"
        )


@then("product holds exactly one consumer on product.order.accepted")
def product_one_consumer(context):
    n = broker.consumers_from(QUEUE, product_ip())
    if n != 1:
        raise AssertionError(f"product holds {n} consumers on {QUEUE}, want 1")


def valid_order_accepted(order_id: str) -> dict:
    """A valid order.accepted envelope for ORDER_ID, as contracts/events.md
    shapes it, with its own envelope id and purchase id."""
    return {
        "id": str(uuid.uuid4()),
        "type": "order.accepted",
        "occurred_at": "2026-12-07T10:20:30Z",
        "version": 1,
        "data": {
            "order_id": order_id,
            "purchase_id": str(uuid.uuid4()),
            "shop_id": "shop_42",
            "accepted_at": "2026-12-07T10:20:30Z",
            "lines": [
                {"sku_id": "019df244-fa20-72b6-a1cf-300ff7354d1d", "quantity": 1}
            ],
        },
    }


def publish_order_accepted(context, body: str, message_id: str) -> None:
    broker.publish(
        scenario.amqp(context),
        settings.EVENTS_EXCHANGE,
        "order.accepted",
        body,
        message_id=message_id,
    )


@when("a valid order.accepted with a new order_id is published to fennel.events")
def publish_valid(context):
    context.order_id = str(uuid.uuid4())
    context.envelope = valid_order_accepted(context.order_id)
    publish_order_accepted(
        context, json.dumps(context.envelope), f"valid-{uuid.uuid4()}"
    )


def log_lines(log: str, field: str, value: str) -> list[dict]:
    """Every JSON line of LOG whose FIELD equals VALUE."""
    if not value:
        raise AssertionError(f"no {field} to look for")
    found = []
    for line in log.splitlines():
        try:
            entry = json.loads(line)
        except ValueError:
            continue
        if isinstance(entry, dict) and field in entry and entry[field] == value:
            found.append(entry)
    return found


def one_compose_line(field: str, value: str) -> dict:
    """Waits up to 20 seconds for a line in the Compose product's log with
    FIELD equal to VALUE, then for the settle window, so a second would show.
    It fails unless there is exactly one."""
    lines = poll(
        lambda: log_lines(docker.compose_logs("product"), field, value),
        lambda found: len(found) > 0,
        20,
    )
    if not lines:
        raise AssertionError(
            f"no line with {field} {value} in product's log within 20 seconds"
        )
    time.sleep(SETTLE_WINDOW)
    lines = log_lines(docker.compose_logs("product"), field, value)
    if len(lines) != 1:
        raise AssertionError(
            f"product's log holds {len(lines)} lines with {field} {value}, want 1: {lines}"
        )
    return lines[0]


@then(
    "product's log holds exactly one line for the order_id, at info level, with the event's id, type, order_id and purchase_id"
)
def logged_valid(context):
    line = one_compose_line("order_id", context.order_id)
    env = context.envelope
    want = {
        "level": "INFO",
        "event_id": env["id"],
        "event_type": env["type"],
        "order_id": env["data"]["order_id"],
        "purchase_id": env["data"]["purchase_id"],
    }
    got = {k: line[k] for k in want if k in line}
    if got != want:
        raise AssertionError(f"the line is {line}, want {want}")


@then("{queue} holds no message, ready or unacknowledged, within {seconds:d} seconds")
def queue_drained(context, queue, seconds):
    def stats():
        return (
            broker.queue_stat(queue, "messages_ready"),
            broker.queue_stat(queue, "messages_unacknowledged"),
        )

    got = poll(stats, lambda s: s == ("0", "0"), seconds)
    if got != ("0", "0"):
        raise AssertionError(
            f"{queue} holds {got[0]} ready and {got[1]} unacknowledged messages after {seconds} seconds"
        )


@when("an order.accepted with no order_id or purchase_id is published to fennel.events")
def publish_invalid(context):
    context.message_id = f"invalid-{uuid.uuid4()}"
    context.bad_body = json.dumps(
        {"type": "order.accepted", "data": {"marker": context.message_id}}
    )
    publish_order_accepted(context, context.bad_body, context.message_id)


@then("product's log holds exactly one line for the message id, at warning level")
def logged_invalid(context):
    line = one_compose_line("message_id", context.message_id)
    if line["level"] != "WARN":
        raise AssertionError(f"the line is {line}, want level WARN")


@then("the message reaches the test queue within {seconds:d} seconds")
def reaches_dead_letter(context, seconds):
    wait_for(
        context.queue,
        lambda m: m.body.decode() == context.bad_body,
        "the invalid message",
        timeout=seconds,
    )


@then("product's log does not hold its AMQP password")
def compose_log_clean(context):
    log = docker.compose_logs("product")
    checks.absent(
        settings.BROKER_PASSWORDS["product"],
        log,
        "product's log",
        control="connected to the broker",
    )


# product containers of a scenario's own.


def start_product(context, amqp_url: str) -> None:
    env = {
        "FENNEL_PRODUCT_DSN": settings.PRODUCT_DSN,
        "FENNEL_PRODUCT_TOKEN_ACCEPTANCE": CONTAINER_TOKEN,
        "FENNEL_PRODUCT_AMQP_URL": amqp_url,
    }
    name = context.containers.start(
        settings.image("product"), "product", env, network=settings.run_network()
    )
    context.container = name
    context.container_env = env
    context.container_started = docker.inspect(name, "{{.State.StartedAt}}")
    context.amqp_password = docker.url_password(amqp_url)


PRODUCT_AMQP = {
    # product-db is on the run's network, and listens on 5432 only.
    "names a host at which nothing listens": lambda: (
        f"amqp://product:{settings.BROKER_PASSWORDS['product']}@product-db:5672"
    ),
    "holds the product user with a wrong password": lambda: (
        "amqp://product:wrong-password-acceptance@rabbitmq:5672"
    ),
}


@given("a product container on the stack's network whose AMQP URL {setting}")
def product_with_amqp(context, setting):
    start_product(context, PRODUCT_AMQP[setting]())


@given(
    "a product container on the stack's network with the AMQP URL compose.yaml gives product"
)
def product_with_compose_amqp(context):
    start_product(
        context,
        config.environment(config.tree_config(), "product", "FENNEL_PRODUCT_AMQP_URL"),
    )


@given("the container serves batch reads within {seconds:d} seconds")
@then("the container serves batch reads within {seconds:d} seconds")
def container_serves(context, seconds):
    url = batch_url([ONE_ID], base=f"http://{context.container}:8080")
    reply = poll(
        lambda: http.call("GET", url, token=CONTAINER_TOKEN),
        lambda r: r.status == 200,
        seconds,
    )
    if reply.status != 200:
        raise AssertionError(
            f"no 200 within {seconds} seconds; {reply.describe()}; log: {docker.logs(context.container)[-1000:]}"
        )


@then(
    'after {seconds:d} seconds more, the container\'s log holds "{text}" exactly once'
)
def logged_once_after(context, seconds, text):
    # The consumer tries again every 2 seconds, so by then it has failed
    # several times, and logged the first failure only.
    time.sleep(seconds)
    n = docker.logs(context.container).count(text)
    if n != 1:
        raise AssertionError(f"the container's log holds {text!r} {n} times, want 1")


@given(
    "the container holds exactly one consumer on product.order.accepted within {seconds:d} seconds"
)
@then(
    "the container holds exactly one consumer on product.order.accepted within {seconds:d} seconds"
)
def container_consumer(context, seconds):
    ip = docker.ip_on_network(context.container)
    n = poll(lambda: broker.consumers_from(QUEUE, ip), lambda n: n == 1, seconds)
    if n != 1:
        raise AssertionError(f"the container holds {n} consumers on {QUEUE}, want 1")


@then("the container logs one of up to 10 valid order.accepted published one a second")
def container_consumes_one(context):
    # The Compose product consumes the queue too, and the broker shares the
    # messages between the two consumers, so the scenario publishes until the
    # container logs one.
    for _ in range(10):
        order_id = str(uuid.uuid4())
        publish_order_accepted(
            context,
            json.dumps(valid_order_accepted(order_id)),
            f"reconnect-{uuid.uuid4()}",
        )
        time.sleep(1)
        if log_lines(docker.logs(context.container), "order_id", order_id):
            return
    raise AssertionError(
        "the container logged none of 10 messages published after the reconnect"
    )


@when(
    "{count:d} valid order.accepted are published to fennel.events, and the container gets SIGTERM"
)
def publish_and_terminate(context, count):
    context.stop_ids = []
    for _ in range(count):
        order_id = str(uuid.uuid4())
        publish_order_accepted(
            context,
            json.dumps(valid_order_accepted(order_id)),
            f"sigterm-{uuid.uuid4()}",
        )
        context.stop_ids.append(order_id)
    context.signalled = time.monotonic()
    docker.run(["docker", "kill", "--signal", "TERM", context.container], check=True)
    docker.run(["docker", "wait", context.container], timeout=30)
    context.stopped = time.monotonic()


@then("the container exits 0 within {seconds:d} seconds of the signal")
def exits_zero(context, seconds):
    code = docker.inspect(context.container, "{{.State.ExitCode}} {{.State.Running}}")
    elapsed = context.stopped - context.signalled
    if code != "0 false" or elapsed >= seconds:
        raise AssertionError(
            f"the container's exit code and running state are {code!r}, {elapsed:.1f} seconds after SIGTERM; "
            f"log: {docker.logs(context.container)[-500:]}"
        )


@then(
    "within {seconds:d} seconds, the container or the Compose product has logged each of the {count:d}"
)
def each_logged(context, seconds, count):
    if len(context.stop_ids) != count:
        raise AssertionError(f"published {len(context.stop_ids)} of {count}")
    container_log = docker.logs(context.container)

    def missing():
        compose_log = docker.compose_logs("product")
        return [
            i
            for i in context.stop_ids
            if not log_lines(container_log, "order_id", i)
            and not log_lines(compose_log, "order_id", i)
        ]

    left = poll(missing, lambda m: not m, seconds)
    if left:
        raise AssertionError(f"no product logged the order_ids {left}")
