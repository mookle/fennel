"""The services of the run, and the containers a scenario starts of their
images: the environment each image needs, where each listens, and how the
suite knows it has started."""

import uuid
from dataclasses import dataclass

from support import broker, checks, contracts, docker, http, settings
from support.events import SkuBatch
from support.watch import poll

# The token the scenario's own product containers accept from the suite.
SUITE_TOKEN = "system-suite-token"


def item_sku_id() -> str:
    """The SKU id a scenario adds to a cart: the first in product's SkuBatch
    example."""
    batch = contracts.openapi_example("product.openapi.yaml", "SkuBatch")
    return batch["items"][0]["sku_id"]


# The demo feature's shops, by the place of their SKU in product's SkuBatch
# example.
SHOPS = {"A": 0, "B": 1}


def shop_sku(shop: str) -> dict:
    """The SKU of shop SHOP, A or B, as product's SkuBatch example gives it."""
    batch = contracts.openapi_example("product.openapi.yaml", "SkuBatch")
    return batch["items"][SHOPS[shop]]


def read_stock() -> http.Reply:
    """GET /v1/skus:batchGet on the run's product for the SKU of each shop."""
    ids = "&".join(f"sku_ids={shop_sku(s)['sku_id']}" for s in SHOPS)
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
    for shop in SHOPS:
        sku_id = shop_sku(shop)["sku_id"]
        found = [item.available_quantity for item in items if item.sku_id == sku_id]
        if len(found) != 1:
            raise AssertionError(
                f"the batch read holds the SKU {sku_id} {len(found)} times, want once; {reply.describe()}"
            )
        quantities[shop] = found[0]
    return quantities


def shop_lines(quantities: dict[str, int]) -> list[tuple[str, str, int]]:
    """The SKU id, the shop id and the quantity of the SKU of each shop in
    QUANTITIES, which maps a shop, A or B, to a quantity. The ids come from
    product's SkuBatch example. The lines are sorted."""
    lines = []
    for shop, quantity in quantities.items():
        sku = shop_sku(shop)
        lines.append((sku["sku_id"], sku["shop_id"], quantity))
    return sorted(lines)


PORTS = {
    "cart": settings.CART_PORT,
    "order": settings.ORDER_PORT,
    "product": settings.PRODUCT_PORT,
}

# How many connections each service holds to the broker.
CONNECTIONS = {"cart": 1, "order": 2, "product": 1}


# Calls to cart, at BASE, the URL of the run's cart or of a container.

# The quantity a scenario adds.
ITEM_QUANTITY = 2


def new_user() -> str:
    """A user id no other scenario uses, so the user has no cart. A user's
    first add creates the user's cart."""
    return f"user-{uuid.uuid4().hex}"


def add_item(base: str, user_id: str) -> http.Reply:
    """Adds ITEM_QUANTITY of the SKU item_sku_id() to the cart of USER_ID."""
    return add(base, user_id, item_sku_id(), ITEM_QUANTITY)


def add(base: str, user_id: str, sku_id: str, quantity: int) -> http.Reply:
    """Adds QUANTITY of the SKU SKU_ID to the cart of USER_ID."""
    # The timeout covers cart's call to product, which ends within 10 seconds.
    return http.call(
        "POST",
        f"{base}/v1/users/{user_id}/cart/items",
        body={"sku_id": sku_id, "quantity": quantity},
        timeout=30,
    )


def checkout(base: str, user_id: str) -> http.Reply:
    """Checks out the cart of USER_ID."""
    # The timeout covers cart's call to product and its publish, which end
    # within about 16 seconds.
    return http.call("POST", f"{base}/v1/users/{user_id}/cart/checkout", timeout=30)


@dataclass(frozen=True)
class Container:
    """A container a scenario started, and the broker password it holds."""

    service: str
    name: str
    started_at: str
    password: str

    def base(self) -> str:
        return f"http://{self.name}:{PORTS[self.service]}"

    def url(self, path: str) -> str:
        return self.base() + path


def secret() -> str:
    """A password or a token that appears nowhere else by chance."""
    return f"secret-{uuid.uuid4().hex}"


def start(
    context,
    service: str,
    password: str,
    broker_host: str = settings.AMQP_HOST,
    env: dict[str, str] | None = None,
) -> Container:
    """Starts the image of SERVICE on the run's network, with a broker URL of
    SERVICE's user, PASSWORD and BROKER_HOST, and the other variables it
    needs, overridden by ENV. It waits until the container answers HTTP, with
    any status, and sets context.container."""
    amqp = f"amqp://{service}:{password}@{broker_host}:{settings.AMQP_PORT}"
    defaults = {
        "cart": {
            "FENNEL_CART_PRODUCT_URL": settings.PRODUCT_URL_FOR_CART,
            "FENNEL_CART_PRODUCT_TOKEN": settings.CART_TOKEN,
            "FENNEL_CART_AMQP_URL": amqp,
        },
        "order": {
            "FENNEL_ORDER_DSN": settings.ORDER_DSN,
            "FENNEL_ORDER_AMQP_URL": amqp,
        },
        "product": {
            "FENNEL_PRODUCT_DSN": settings.PRODUCT_DSN,
            "FENNEL_PRODUCT_TOKEN_SUITE": SUITE_TOKEN,
            "FENNEL_PRODUCT_AMQP_URL": amqp,
        },
    }[service]
    name = context.containers.start(
        settings.image(service),
        service,
        defaults | (env or {}),
        network=settings.run_network(),
    )
    container = Container(
        service,
        name,
        docker.inspect(name, "{{.State.StartedAt}}"),
        password,
    )
    context.container = container
    reply = poll(
        lambda: http.call("GET", container.url("/"), timeout=5),
        lambda r: r.status != 0,
        settings.START_TIMEOUT,
    )
    if reply.status == 0:
        raise AssertionError(
            f"the {service} container did not answer within {settings.START_TIMEOUT:g} seconds; "
            f"{reply.describe()}; log: {docker.logs(name)[-1000:]}"
        )
    return container


def await_consumer(container: Container, queue: str) -> None:
    """Waits until CONTAINER holds one consumer on QUEUE."""
    ip = docker.ip_on_network(container.name)
    n = poll(
        lambda: broker.consumers_from(queue, ip),
        lambda n: n == 1,
        settings.START_TIMEOUT,
    )
    if n != 1:
        raise AssertionError(
            f"the container holds {n} consumers on {queue} after {settings.START_TIMEOUT:g} seconds, want 1"
        )


@dataclass(frozen=True)
class Postgres:
    """A Postgres of the scenario's own, whose database, user and password
    are each named SERVICE, as compose.yaml gives SERVICE's database."""

    name: str
    service: str

    def dsn(self) -> str:
        s = self.service
        return f"postgres://{s}:{s}@{self.name}:5432/{s}"

    def stop(self) -> None:
        docker.run(["docker", "stop", self.name], check=True)

    def start(self) -> None:
        docker.run(["docker", "start", self.name], check=True)
        self.ready()

    def ready(self) -> None:
        """Waits until the Postgres accepts connections over TCP. The image's
        first server listens on its socket only, so a TCP connection means
        the real server is up."""
        s = self.service
        probe = [
            "docker",
            "exec",
            self.name,
            "pg_isready",
            "-h",
            "127.0.0.1",
            "-U",
            s,
            "-d",
            s,
        ]
        ready = poll(
            lambda: docker.run(probe), lambda r: r.code == 0, settings.START_TIMEOUT
        )
        if ready.code != 0:
            raise AssertionError(
                f"the scenario's Postgres did not accept connections: {docker.logs(self.name)[-500:]}"
            )


def start_postgres(context, service: str) -> Postgres:
    """Starts a Postgres of the scenario's own for SERVICE on the run's
    network, waits until it accepts connections, and sets context.db."""
    name = context.containers.start(
        "postgres:18",
        f"{service}-db",
        {
            "POSTGRES_DB": service,
            "POSTGRES_USER": service,
            "POSTGRES_PASSWORD": service,
        },
        network=settings.run_network(),
    )
    db = Postgres(name, service)
    db.ready()
    context.db = db
    return db


def not_restarted(name: str, started_at: str) -> None:
    """The container NAME runs, has not restarted, and has the start time
    STARTED_AT."""
    state = docker.inspect(
        name, "{{.State.StartedAt}} {{.RestartCount}} {{.State.Running}}"
    )
    want = f"{started_at} 0 true"
    if state != want:
        raise AssertionError(
            f"the start time, restart count and running state of {name} are {state!r}, want {want!r}"
        )


def run_connections(service: str) -> list[str]:
    """The broker's connections from SERVICE of the run's project."""
    return broker.connections_from(docker.ip_on_network(docker.container_of(service)))


def await_connections(service: str) -> list[str]:
    """Waits until SERVICE of the run's project holds its connections to the
    broker, and returns their names."""
    want = CONNECTIONS[service]
    names = poll(
        lambda: run_connections(service),
        lambda n: len(n) == want,
        settings.EVENT_TIMEOUT,
    )
    if len(names) != want:
        raise AssertionError(
            f"{service} holds the connections {names} after {settings.EVENT_TIMEOUT:g} seconds, want {want}"
        )
    return names


def reconnect(service: str) -> None:
    """Waits until SERVICE of the run's project holds its connections to the
    broker, and restarts it when it does not."""
    want = CONNECTIONS[service]
    names = poll(
        lambda: run_connections(service),
        lambda n: len(n) == want,
        settings.EVENT_TIMEOUT,
    )
    if len(names) != want:
        docker.compose("restart", service, check=True)
        docker.restore(service)
        await_connections(service)
