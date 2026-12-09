"""Steps about the broker: its topology, its users, test queues, and the
dead-lettering of rejected messages."""

import uuid

from behave import given, then, when

from support import broker, docker, scenario, settings
from support.watch import expect_none_before, expect_one, poll

SERVICE_QUEUES = ["order.purchase.submitted", "product.order.accepted"]


def management_json(path: str):
    reply = broker.management("GET", path)
    if reply.status != 200:
        raise AssertionError(
            f"GET {path} gave status {reply.status}: {reply.text[:500]}"
        )
    return reply.json()


@given("a test queue bound to {exchange} with routing key {key}")
def test_queue(context, exchange, key):
    queue = broker.TestQueue(scenario.amqp(context), exchange, key)
    context.queues[key] = queue
    context.queue = queue


@then("the management API's overview replies 200 within {seconds:d} seconds")
def overview(context, seconds):
    reply = poll(
        lambda: broker.management("GET", "/overview"),
        lambda r: r.status == 200,
        seconds,
    )
    if reply.status != 200:
        raise AssertionError(
            f"GET /overview gave status {reply.status} after {seconds} seconds"
        )


@then(
    "the broker holds an exchange {exchange} of type {kind}, durable and not auto-delete"
)
def exchange_holds(context, exchange, kind):
    j = management_json(f"/exchanges/%2F/{broker.quote(exchange)}")
    got = (j["type"], j["durable"], j["auto_delete"])
    if got != (kind, True, False):
        raise AssertionError(
            f"{exchange} has type, durable and auto_delete {got}, want {(kind, True, False)}"
        )


@then("the broker holds a queue {queue}, durable, with x-queue-type quorum")
def queue_holds(context, queue):
    j = management_json(f"/queues/%2F/{broker.quote(queue)}")
    got = (j["durable"], j["arguments"]["x-queue-type"])
    if got != (True, "quorum"):
        raise AssertionError(
            f"{queue} has durable and x-queue-type {got}, want (True, 'quorum')"
        )


@then("{exchange} binds {queue} with routing key {key} and no other")
def binds(context, exchange, queue, key):
    j = management_json(f"/queues/%2F/{broker.quote(queue)}/bindings")
    keys = [b["routing_key"] for b in j if b["source"] == exchange]
    if keys != [key]:
        raise AssertionError(
            f"{exchange} binds {queue} with the routing keys {keys}, want [{key!r}]"
        )


@when("a message with a marker is published to {exchange} with routing key {key}")
def publish_marker(context, exchange, key):
    context.marker = f"marker-{uuid.uuid4()}"
    context.exchange = exchange
    broker.publish(scenario.amqp(context), exchange, key, context.marker)


def is_marked(context):
    return lambda m: m.body.decode(errors="replace") == context.marker


@then("the marked message reaches the test queue bound with {key} exactly once")
def marked_once(context, key):
    expect_one(context.queues[key], is_marked(context), "marked message")


@then(
    "the marked message reaches the test queue bound with {key} exactly once, within {seconds:d} seconds"
)
def marked_once_within(context, key, seconds):
    expect_one(
        context.queues[key], is_marked(context), "marked message", timeout=seconds
    )


@then(
    "the marked message does not reach the test queue bound with {key}, which a message published with {other} reaches"
)
def marked_absent(context, key, other):
    if key != other:
        raise AssertionError(
            f"the control goes with {other}, and the queue is bound with {key}"
        )
    if not context.marker:
        raise AssertionError("no marker to look for")
    control = f"control-{uuid.uuid4()}"
    broker.publish(scenario.amqp(context), context.exchange, other, control)
    expect_none_before(
        context.queues[key],
        is_marked(context),
        lambda m: m.body.decode(errors="replace") == control,
        "the marked message",
        "the control message",
    )


@then("the broker's users are exactly cart, dev, order and product")
def users(context):
    names = sorted(u["name"] for u in management_json("/users"))
    if names != ["cart", "dev", "order", "product"]:
        raise AssertionError(f"the broker's users are {names}")


@then("{user} authenticates with its password")
def authenticates(context, user):
    result = docker.compose(
        "exec",
        "-T",
        "rabbitmq",
        "rabbitmqctl",
        "-q",
        "authenticate_user",
        user,
        settings.BROKER_PASSWORDS[user],
    )
    if result.code != 0:
        raise AssertionError(f"{user} does not authenticate: {result.output[-500:]}")


@then("{user} has configure, write and read .* on the vhost, and no tags")
def permissions(context, user):
    p = management_json(f"/permissions/%2F/{user}")
    got = (p["configure"], p["write"], p["read"])
    if got != (".*", ".*", ".*"):
        raise AssertionError(f"{user} has configure, write and read {got}")
    tags = management_json(f"/users/{user}")["tags"]
    if tags not in ([], ""):
        raise AssertionError(f"{user} has the tags {tags!r}")


@then("dev has the administrator tag")
def dev_admin(context):
    tags = management_json("/users/dev")["tags"]
    if "administrator" not in tags:
        raise AssertionError(f"dev has the tags {tags!r}")


# Dead-letter queues (task 012).


def effective_policy(queue: str) -> dict | None:
    """The effective policy of QUEUE, or None while the management API reports
    none."""
    j = management_json(f"/queues/%2F/{broker.quote(queue)}")
    if "effective_policy_definition" not in j or not j["effective_policy_definition"]:
        return None
    return j["effective_policy_definition"]


@given("the broker reports the policy of each service queue")
@then("the broker reports the policy of each service queue")
def policies_reported(context):
    # The management API reports a queue's policy from statistics it collects
    # every few seconds, so after a start it may show none for a while.
    for queue in SERVICE_QUEUES:
        policy = poll(lambda q=queue: effective_policy(q), lambda p: p is not None, 30)
        if policy is None:
            raise AssertionError(
                f"the broker reports no policy for {queue} within 30 seconds"
            )


@then(
    "the effective policy of {queue} dead-letters through fennel.dead-letter with routing key {key}, at least once, "
    "rejects publishes on overflow, and limits deliveries to 20"
)
def dead_letter_policy(context, queue, key):
    if queue != key:
        raise AssertionError(f"the routing key {key} is not the queue's name {queue}")
    check_policy(queue)


def check_policy(queue: str) -> None:
    policy = effective_policy(queue)
    want = {
        "dead-letter-exchange": settings.DEAD_LETTER_EXCHANGE,
        "dead-letter-routing-key": queue,
        "dead-letter-strategy": "at-least-once",
        "overflow": "reject-publish",
        "delivery-limit": 20,
    }
    if policy is None or {k: policy[k] for k in want if k in policy} != want:
        raise AssertionError(
            f"the effective policy of {queue} is {policy}, want {want}"
        )


@then("the effective policy of {queue} sets no dead-letter exchange")
def no_dead_letter_exchange(context, queue):
    check_no_dlx(queue)


def check_no_dlx(queue: str) -> None:
    j = management_json(f"/queues/%2F/{broker.quote(queue)}")
    # The control: the same read finds the queue's own name.
    if j["name"] != queue:
        raise AssertionError(f"the broker returned {j['name']} for {queue}")
    policy = effective_policy(queue)
    if policy is not None and "dead-letter-exchange" in policy:
        raise AssertionError(f"the effective policy of {queue} is {policy}")


@then("the arguments of {queue} are x-queue-type quorum and nothing else")
def arguments(context, queue):
    check_arguments(queue)


def check_arguments(queue: str) -> None:
    args = management_json(f"/queues/%2F/{broker.quote(queue)}")["arguments"]
    if args != {"x-queue-type": "quorum"}:
        raise AssertionError(f"the arguments of {queue} are {args}")


@given("the {service} service is stopped, so {queue} has no consumer")
def service_stopped(context, service, queue):
    scenario.touch(context, service)
    docker.compose("stop", service, check=True)
    consumers = poll(
        lambda: broker.queue_stat(queue, "consumers"), lambda n: n == "0", 30
    )
    if consumers != "0":
        raise AssertionError(
            f"{queue} has {consumers} consumers after {service} stopped"
        )


@given("{queue} is emptied")
def emptied(context, queue):
    scenario.amqp(context).queue_purge(queue=queue)
    messages = broker.queue_stat(queue, "messages")
    if messages != "0":
        raise AssertionError(f"{queue} holds {messages} messages after the purge")


@when("the marked message is taken from {queue} and rejected without requeue")
def reject_marked(context, queue):
    channel = scenario.amqp(context)

    def get():
        return channel.basic_get(queue=queue, auto_ack=False)

    method, _, body = poll(get, lambda r: r[0] is not None, 10, interval=0.2)
    if method is None:
        raise AssertionError(f"{queue} gave no message within 10 seconds")
    if body.decode(errors="replace") != context.marker:
        channel.basic_nack(delivery_tag=method.delivery_tag, requeue=True)
        raise AssertionError(
            f"{queue} gave {body[:200]!r}, want the marked message, the only one it should hold"
        )
    channel.basic_reject(delivery_tag=method.delivery_tag, requeue=False)


@when("rabbitmq is recreated on the volume it already holds")
def recreate_rabbitmq(context):
    scenario.touch(context, "rabbitmq")
    docker.compose(
        "up", "-d", "--force-recreate", "--wait", "--no-build", "rabbitmq", check=True
    )
    overview(context, 30)


@then(
    "for each service queue, the broker holds the dead-letter queue, its binding and the policies"
)
def whole_topology(context):
    for queue in SERVICE_QUEUES:
        queue_holds(context, f"{queue}.dead-letter")
        binds(context, settings.DEAD_LETTER_EXCHANGE, f"{queue}.dead-letter", queue)
        check_policy(queue)
        check_no_dlx(f"{queue}.dead-letter")
        check_arguments(queue)


@when("the broker closes the container's connection")
def close_connection(context):
    ip = docker.ip_on_network(context.container)
    names = poll(lambda: broker.connections_from(ip), lambda n: len(n) == 1, 30)
    if len(names) != 1:
        raise AssertionError(
            f"the container holds {len(names)} connections after 30 seconds, want 1: {names}"
        )
    context.first_connections = names
    broker.close_connection(names[0])


@then("the container opens a new connection within {seconds:d} seconds")
def new_connection(context, seconds):
    ip = docker.ip_on_network(context.container)
    names = poll(
        lambda: broker.connections_from(ip),
        lambda n: len(n) == 1 and n[0] not in context.first_connections,
        seconds,
    )
    if len(names) != 1 or names[0] in context.first_connections:
        raise AssertionError(
            f"the container holds the connections {names}, want one new one"
        )
