"""The services of the run, and the containers a scenario starts of their
images: the environment each image needs, where each listens, and how the
suite knows it has started."""

import uuid
from dataclasses import dataclass

from support import broker, contracts, docker, http, settings
from support.events import CartCreated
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


def create_cart(base: str) -> http.Reply:
    return http.call("POST", f"{base}/v1/carts")


def new_cart(base: str) -> str:
    """Creates a cart, and returns its id."""
    reply = create_cart(base)
    if reply.status != 201:
        raise AssertionError(f"want status 201; {reply.describe()}")
    return reply.decode(CartCreated).id


def add_item(base: str, cart_id: str) -> http.Reply:
    """Adds ITEM_QUANTITY of the SKU item_sku_id() to the cart CART_ID."""
    return add(base, cart_id, item_sku_id(), ITEM_QUANTITY)


def add(base: str, cart_id: str, sku_id: str, quantity: int) -> http.Reply:
    """Adds QUANTITY of the SKU SKU_ID to the cart CART_ID."""
    # The timeout covers the retries of cart's call to product, about 7 seconds.
    return http.call(
        "POST",
        f"{base}/v1/carts/{cart_id}/items",
        body={"sku_id": sku_id, "quantity": quantity},
        timeout=30,
    )


def checkout(base: str, cart_id: str) -> http.Reply:
    return http.call("POST", f"{base}/v1/carts/{cart_id}/checkout", timeout=30)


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
