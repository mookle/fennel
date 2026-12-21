"""Steps more than one domain uses: the containers a scenario starts of any
service, SIGTERM to one of them, the run's services' connections to the
broker, and what a log must not hold."""

import time

from behave import given, then, when

from support import broker, checks, docker, http, services, settings
from support.watch import hold, poll

# What each service logs when it cannot connect to the broker, and when it
# loses its connection.
CANNOT_CONNECT = "cannot connect to the broker"
LOST_CONNECTION = "lost the connection to the broker"


@given("a {service} container of the scenario's own with no broker to reach")
def container_no_broker(context, service):
    services.start(
        context,
        service,
        services.secret(),
        broker_host=settings.NO_BROKER_HOSTS[service],
    )


@given(
    "a {service} container of the scenario's own whose broker password the broker refuses"
)
def container_refused(context, service):
    services.start(context, service, services.secret())


def request(container: services.Container, kind: str) -> http.Reply:
    """Sends the request KIND to CONTAINER: an add to the cart of a new user,
    a health request, or a batch read."""
    if kind == "an add":
        return services.add_item(container.base(), services.new_user())
    if kind == "a health request":
        return http.call("GET", container.url("/healthz"), timeout=5)
    if kind == "a batch read":
        return http.call(
            "GET",
            container.url(f"/v1/skus:batchGet?sku_ids={services.item_sku_id()}"),
            token=services.SUITE_TOKEN,
        )
    raise AssertionError(f"no such request: {kind}")


@given("the container replies {status:d} to {kind}")
@then("the container replies {status:d} to {kind}")
def container_replies(context, status, kind):
    reply = poll(
        lambda: request(context.container, kind),
        lambda r: r.status == status,
        settings.EVENT_TIMEOUT,
    )
    checks.status(reply, status)


def log_holds(container: str, text: str) -> str:
    """Waits until the log of CONTAINER holds TEXT, and returns the log."""
    log = poll(
        lambda: docker.logs(container), lambda out: text in out, settings.START_TIMEOUT
    )
    if text not in log:
        raise AssertionError(
            f"the log of {container} does not hold {text!r} after {settings.START_TIMEOUT:g} seconds: {log[-1000:]}"
        )
    return log


@then(
    "the container's log reports that it cannot connect to the broker, and does not hold its broker password"
)
def container_log_clean(context):
    container = context.container
    log = log_holds(container.name, CANNOT_CONNECT)
    checks.absent(
        container.password, log, "the container's log", control=CANNOT_CONNECT
    )


@then("the container has not restarted")
def container_not_restarted(context):
    services.not_restarted(context.container.name, context.container.started_at)


# The run's services and the broker.


@given("{service} is connected to the broker")
def connected(context, service):
    services.await_connections(service)


@when("the broker closes {service}'s connections")
def close_connections(context, service):
    # Each service opens new connections on its own. Should it not, the
    # cleanup restarts it, so later scenarios find it connected.
    context.add_cleanup(services.reconnect, service)
    names = services.await_connections(service)
    container = docker.container_of(service)
    context.closed = names
    context.started_at = docker.inspect(container, "{{.State.StartedAt}}")
    for name in names:
        broker.close_connection(name)


@then("{service} opens new connections to the broker, without a restart")
def new_connections(context, service):
    want = services.CONNECTIONS[service]

    def new():
        return [n for n in services.run_connections(service) if n not in context.closed]

    names = poll(new, lambda n: len(n) == want, settings.EVENT_TIMEOUT)
    if len(names) != want:
        raise AssertionError(
            f"{service} holds the new connections {names} after {settings.EVENT_TIMEOUT:g} seconds, want {want}"
        )
    services.not_restarted(docker.container_of(service), context.started_at)


@then(
    "{service}'s log reports the lost connection, and does not hold its broker password"
)
def run_log_clean(context, service):
    log = poll(
        lambda: docker.compose_logs(service),
        lambda out: LOST_CONNECTION in out,
        settings.EVENT_TIMEOUT,
    )
    checks.absent(
        settings.BROKER_PASSWORDS[service],
        log,
        f"{service}'s log",
        control=LOST_CONNECTION,
    )


# The service queues whose consumers act on a Purchase: order's, which
# publishes the order.accepted, and product's, which consumes it.
FLOW_QUEUES = ("order.purchase.submitted", "product.order.accepted")


@given("order and product have handled every message published before")
def flow_caught_up(context):
    # It publishes nothing, so the demo feature causes no work of its own.
    # order acks a purchase.submitted before it publishes its order.accepted,
    # so an empty queue alone does not show that its work has finished; the
    # queues must stay empty for a window that spans the management API's
    # refresh, or the whole window could read one stale sample.
    hold(
        lambda: {q: broker.queue_counts(q) for q in FLOW_QUEUES},
        lambda counts: all(
            (c.messages_ready, c.messages_unacknowledged) == (0, 0)
            for c in counts.values()
        ),
        f"no ready and no unacknowledged message on {' and '.join(FLOW_QUEUES)}",
        window=settings.QUEUE_SETTLE_WINDOW,
    )


# The Postgres of the scenario's own that services.start_postgres started,
# for order or for product.


@when("the scenario's Postgres stops")
def db_stops(context):
    context.db.stop()


@when("the scenario's Postgres starts again")
def db_starts(context):
    context.db.start()


# SIGTERM to a container of the scenario's own, of order or of product.


@when("the container gets SIGTERM")
def terminate(context):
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
