"""Steps about cart: its API, its containers, its config, and the
purchase.submitted message it publishes on checkout."""

import time

from behave import given, then, when

from support import broker, checks, config, docker, http, settings
from support.events import (
    CartCreated,
    CheckoutAccepted,
    Envelope,
    Error,
    PurchaseSubmitted,
)
from support.payload import decode, decode_json
from support.watch import expect_one, poll

# The SKU ids the scenarios add. None of them needs to exist in product, which
# answers every batchGet with the SkuBatch example.
SKUS = {
    "SKU A": "0190a1b2-c3d4-7e5f-8a6b-7c8d9e0f1a2b",
    "SKU B": "3f2504e0-4f89-41d3-9a0c-0305e82c3301",
    "SKU C": "019df244-fa20-72b6-a1cf-300ff7354d1d",
}
# A cart id that POST /v1/carts never returns.
OTHER_CART_ID = "5b6c7d8e-9f0a-4b1c-8d2e-3f4a5b6c7d8e"
# What a cart container gets when a scenario gives it no value of its own.
CART_AMQP_URL = f"amqp://cart:{settings.BROKER_PASSWORDS['cart']}@rabbitmq:5672"
ANY_TOKEN = "acceptance-token"


def fixed_cart_id() -> str:
    """The fixed cart id, from the CartCreated example in the cart contract,
    which holds the same value as cart's router."""
    return decode(CartCreated, config.example("cart.openapi.yaml", "CartCreated")).id


def fixed_purchase_id() -> str:
    """The fixed purchase id, from the PurchaseSubmittedExample in the cart
    contract, which holds the same value as cart's checkout."""
    return decode(
        CheckoutAccepted,
        config.example("cart.openapi.yaml", "PurchaseSubmittedExample"),
    ).purchase_id


def create(base: str = settings.CART_URL) -> http.Reply:
    return http.call("POST", f"{base}/v1/carts")


def add(
    cart_id: str, sku: str, quantity: int, base: str = settings.CART_URL
) -> http.Reply:
    # The timeout covers the retries of cart's call to product, about 7 seconds.
    return http.call(
        "POST",
        f"{base}/v1/carts/{cart_id}/items",
        body={"sku_id": sku, "quantity": quantity},
        timeout=30,
    )


def checkout(cart_id: str, base: str = settings.CART_URL) -> http.Reply:
    return http.call("POST", f"{base}/v1/carts/{cart_id}/checkout", timeout=30)


def record(context, kind: str, reply: http.Reply) -> None:
    context.replies.setdefault(kind, []).append(reply)
    context.reply = reply


def last(context, kind: str) -> http.Reply:
    return context.replies[kind][-1]


# Readiness. product may still be migrating its database once its container
# runs, and cart connects to the broker in the background, so a feature
# waits until cart serves what it needs. A checkout that returns 502 publishes
# nothing.


@given("cart accepts items")
def cart_accepts_items(context):
    reply = poll(
        lambda: add(fixed_cart_id(), SKUS["SKU A"], 2), lambda r: r.status == 201, 60
    )
    checks.status(reply, 201)


@given("cart accepts checkouts")
def cart_accepts_checkouts(context):
    reply = poll(lambda: checkout(fixed_cart_id()), lambda r: r.status == 202, 60)
    checks.status(reply, 202)


@given("cart accepts items and checkouts")
def cart_accepts_items_and_checkouts(context):
    cart_accepts_items(context)
    cart_accepts_checkouts(context)


# The API.


@given("a client created a cart")
@when("a client creates a cart")
@when("a client creates a cart again")
def a_client_creates_a_cart(context):
    record(context, "create", create())


@when("a client adds {quantity:d} of {sku} to the cart it created")
def add_to_created(context, quantity, sku):
    cart_id = last(context, "create").decode(CartCreated).id
    record(context, "add", add(cart_id, SKUS[sku], quantity))


@when(
    "a client adds {quantity:d} of {sku} to a cart id that differs from the created one"
)
def add_to_other(context, quantity, sku):
    created = last(context, "create").decode(CartCreated).id
    if created == OTHER_CART_ID:
        raise AssertionError(
            f"create returned {created}, the id the scenario uses as one it never returned"
        )
    record(context, "add", add(OTHER_CART_ID, SKUS[sku], quantity))


@when("a client adds {quantity:d} of {sku} to the fixed cart")
def add_to_fixed(context, quantity, sku):
    record(context, "add", add(fixed_cart_id(), SKUS[sku], quantity))


@when("a client checks out the cart it created")
@when("a client checks out the cart it created again")
def checkout_created(context):
    cart_id = last(context, "create").decode(CartCreated).id
    record(context, "checkout", checkout(cart_id))


@when(
    "a client with no credentials creates a cart twice, adds two items to it and one to a cart id create never returned, and checks it out twice"
)
def every_route(context):
    a_client_creates_a_cart(context)
    a_client_creates_a_cart(context)
    add_to_created(context, 2, "SKU A")
    add_to_created(context, 7, "SKU B")
    add_to_other(context, 2, "SKU A")
    checkout_created(context)
    checkout_created(context)


@then("each create replied 201 with an id that is a lowercase UUIDv7")
def creates_replied(context):
    for reply in context.replies["create"]:
        checks.status(reply, 201)
        checks.uuidv7(reply.decode(CartCreated).id, "the cart id")


@then("both creates returned the same id")
def creates_same(context):
    first, second = (r.decode(CartCreated).id for r in context.replies["create"])
    if first != second:
        raise AssertionError(f"the first create returned {first}, the second {second}")


@then("the add replied {status:d}, echoing {sku} and the number {quantity:d}")
def add_echoed(context, status, sku, quantity):
    reply = last(context, "add")
    checks.status(reply, status)
    want = {"sku_id": SKUS[sku], "quantity": quantity}
    # Compared as parsed JSON, so the quantity must come back as a number.
    if reply.json() != want:
        raise AssertionError(f"the add replied {reply.text!r}, want {want}")


@then("each checkout replied 202 with a purchase_id that is a lowercase UUIDv7")
def checkouts_replied(context):
    for reply in context.replies["checkout"]:
        checks.status(reply, 202)
        checks.uuidv7(reply.decode(CheckoutAccepted).purchase_id, "the purchase_id")


@then("both checkouts returned the same purchase_id")
def checkouts_same(context):
    first, second = (
        r.decode(CheckoutAccepted).purchase_id for r in context.replies["checkout"]
    )
    if first != second:
        raise AssertionError(
            f"the first checkout returned {first}, the second {second}"
        )


@then("the purchase_id differs from the cart id")
def purchase_not_cart(context):
    purchase_id = last(context, "checkout").decode(CheckoutAccepted).purchase_id
    cart_id = last(context, "create").decode(CartCreated).id
    if purchase_id == cart_id:
        raise AssertionError(f"the purchase_id and the cart id are both {cart_id}")


@then("every create replied 201, every add 201 and every checkout 202")
def every_status(context):
    for kind, want in (("create", 201), ("add", 201), ("checkout", 202)):
        for reply in context.replies[kind]:
            checks.status(reply, want)


@then("every one of those replies is JSON")
def every_json(context):
    for replies in context.replies.values():
        for reply in replies:
            checks.json_media_type(reply)


@then("the {kind} replied {status:d} with the error code {code}")
def error_reply(context, kind, status, code):
    reply = last(context, kind)
    checks.status(reply, status)
    checks.json_media_type(reply)
    error = reply.decode(Error)
    if error.code != code:
        raise AssertionError(
            f"the error code is {error.code!r}, want {code!r}: {reply.text!r}"
        )


# cart containers of a scenario's own.


def start_cart(
    context,
    hint: str,
    product_url: str | None = settings.PRODUCT_URL_FOR_CART,
    token: str | None = ANY_TOKEN,
    amqp_url: str | None = CART_AMQP_URL,
    network: str | None = None,
) -> str:
    """Starts the cart image, and returns the container's name."""
    env = {
        "FENNEL_CART_PRODUCT_URL": product_url,
        "FENNEL_CART_PRODUCT_TOKEN": token,
        "FENNEL_CART_AMQP_URL": amqp_url,
    }
    name = context.containers.start(settings.image("cart"), hint, env, network=network)
    context.container = name
    context.container_env = env
    context.container_started = docker.inspect(name, "{{.State.StartedAt}}")
    context.amqp_password = docker.url_password(amqp_url) if amqp_url else ""
    return name


def container_base(context) -> str:
    return f"http://{context.container}:4000"


def wait_cart_healthz(context) -> None:
    url = container_base(context) + "/healthz"
    reply = poll(lambda: http.call("GET", url), lambda r: r.status == 200, 60)
    if reply.status != 200:
        raise AssertionError(
            f"no 200 from the container's health within 60 seconds; {reply.describe()}; log: {docker.logs(context.container)[-1000:]}"
        )


def cart_token() -> str:
    """The token product accepts from cart, from the tree's resolved config."""
    token = config.environment(
        config.tree_config(), "product", "FENNEL_PRODUCT_TOKEN_CART"
    )
    if not token.strip():
        raise AssertionError("product's FENNEL_PRODUCT_TOKEN_CART is empty")
    return token


PRODUCT_SETTINGS = {
    "a token product does not accept": (
        settings.PRODUCT_URL_FOR_CART,
        "not-a-product-token",
    ),
    "the token product accepts and a product URL at which nothing listens": (
        "http://127.0.0.1:1/v1",
        None,
    ),
}


@given("a cart container on the stack's network, with {setting}")
def cart_with_product_setting(context, setting):
    url, token = PRODUCT_SETTINGS[setting]
    start_cart(
        context,
        "cart",
        product_url=url,
        token=token or cart_token(),
        network=settings.run_network(),
    )
    wait_cart_healthz(context)


@when("a client adds {quantity:d} of {sku} to the fixed cart on that container")
def add_on_container(context, quantity, sku):
    record(
        context,
        "add",
        add(fixed_cart_id(), SKUS[sku], quantity, base=container_base(context)),
    )


@then(
    "the add's reply holds neither the token product accepts from cart nor the container's token"
)
def add_holds_no_token(context):
    reply = last(context, "add")
    for token in (cart_token(), context.container_env["FENNEL_CART_PRODUCT_TOKEN"]):
        checks.absent(
            token, reply.text, "the add's reply", control="product_unavailable"
        )


@given("a cart container on no network that reaches product")
def cart_off_network(context):
    # Docker's default network, where no product runs, so the Compose URL of
    # product names no host the container can reach.
    start_cart(context, "cart-no-product", token=cart_token())


@then("the container passes cart's healthcheck within {seconds:d} seconds")
def passes_cart_healthcheck(context, seconds):
    # The Compose healthcheck of cart, run in the container as Compose would
    # run it, asks for GET /healthz and passes on a 200.
    command = config.healthcheck_command(config.run_config(), "cart")
    result = poll(
        lambda: docker.run(["docker", "exec", context.container] + command, timeout=10),
        lambda r: r.code == 0,
        seconds,
    )
    if result.code != 0:
        raise AssertionError(
            f"cart's healthcheck exits {result.code} in the container: {result.output[-500:]}"
        )


@then("the container cannot reach product")
def cannot_reach_product(context):
    # The control: the same probe reaches the container's own port.
    probe = "exec 3<>/dev/tcp/{host}/{port}"
    control = docker.run(
        [
            "docker",
            "exec",
            context.container,
            "bash",
            "-c",
            probe.format(host="127.0.0.1", port=4000),
        ],
        timeout=10,
    )
    if control.code != 0:
        raise AssertionError(
            f"the probe cannot reach the container's own port, so it proves nothing: {control.output}"
        )
    result = docker.run(
        [
            "docker",
            "exec",
            context.container,
            "bash",
            "-c",
            probe.format(host="product", port=8080),
        ],
        timeout=10,
    )
    if result.code == 0:
        raise AssertionError(
            "the container reaches product, so the check proves nothing"
        )


# cart's config (task 004).


@then(
    "the configuration gives product a non-empty cart token, and gives cart the same token"
)
def cart_token_shared(context):
    tree = config.tree_config()
    token = config.environment(tree, "product", "FENNEL_PRODUCT_TOKEN_CART")
    if not token:
        raise AssertionError("product's FENNEL_PRODUCT_TOKEN_CART is empty")
    cart_side = config.environment(tree, "cart", "FENNEL_CART_PRODUCT_TOKEN")
    if cart_side != token:
        raise AssertionError(
            f"cart's FENNEL_CART_PRODUCT_TOKEN is {cart_side!r}, want {token!r}"
        )


@then("the configured cart token holds more than whitespace")
def cart_token_not_blank(context):
    cart_token()


@then("the configuration gives cart the product URL on the stack's network")
def cart_product_url(context):
    url = config.environment(config.tree_config(), "cart", "FENNEL_CART_PRODUCT_URL")
    if url != settings.PRODUCT_URL_FOR_CART:
        raise AssertionError(
            f"FENNEL_CART_PRODUCT_URL is {url!r}, want {settings.PRODUCT_URL_FOR_CART!r}"
        )


@then("the cart token's value appears exactly once in compose.yaml")
def token_once(context):
    token = cart_token()
    n = config.repo_text("compose.yaml").count(token)
    if n != 1:
        raise AssertionError(f"{token!r} appears {n} times in compose.yaml, want 1")


@then("neither product nor cart depends on the other")
def no_mutual_dependency(context):
    tree = config.tree_config()
    config.dependency_control(tree)
    for a, b in (("product", "cart"), ("cart", "product")):
        if b in config.depends_on(tree, a):
            raise AssertionError(f"{a} depends_on {b}")


@then(
    "product answers a request with the configured cart token with 200, within {seconds:d} seconds"
)
def product_takes_cart_token(context, seconds):
    token = cart_token()
    url = settings.PRODUCT_URL + "/v1/products"
    reply = poll(
        lambda: http.call("GET", url, token=token), lambda r: r.status == 200, seconds
    )
    checks.status(reply, 200)


CART_CONFIG = {
    "the product URL on the stack's network": lambda: settings.PRODUCT_URL_FOR_CART,
    "the configured cart token": cart_token,
}


@then("cart's running application config holds {key} as {value}")
def cart_runtime_config(context, key, value):
    want = CART_CONFIG[value]()
    expr = f"IO.puts(Application.fetch_env!(:cart, :{key}))"
    result = docker.compose(
        "exec", "-T", "cart", "/app/bin/cart", "rpc", expr, merge=False
    )
    got = result.output.replace("\r", "").rstrip("\n")
    if result.code != 0 or got != want:
        raise AssertionError(
            f"bin/cart rpc printed {got[:500]!r} and exited {result.code}, want {want!r}: {result.errors[-300:]}"
        )


# The purchase.submitted message (task 007).


@when("a client checks out the fixed cart")
def checkout_fixed(context):
    context.checkout_started = time.time()
    record(context, "checkout", checkout(fixed_cart_id()))


@when("a client checks out the fixed cart on that container")
def checkout_on_container(context):
    context.checkout_started = time.time()
    record(context, "checkout", checkout(fixed_cart_id(), base=container_base(context)))


@then("the checkout replied 202 with exactly the fixed purchase_id")
def checkout_fixed_reply(context):
    reply = last(context, "checkout")
    checks.status(reply, 202)
    want = {"purchase_id": fixed_purchase_id()}
    if reply.json() != want:
        raise AssertionError(f"the checkout replied {reply.text!r}, want {want}")


def is_purchase_submitted(message: broker.Message) -> bool:
    return message.routing_key == "purchase.submitted"


@then("exactly one purchase.submitted reaches the test queue")
def one_purchase_submitted(context):
    queue = context.queues["purchase.submitted"]
    context.message = expect_one(
        queue, is_purchase_submitted, "purchase.submitted message"
    )


@then("the test queue holds the purchase.submitted at once")
def at_once(context):
    queue = context.queues["purchase.submitted"]
    message = queue.take()
    if message is None:
        raise AssertionError(f"{queue.name} held no message straight after the 202")
    context.message = message
    data = decode(PurchaseSubmitted, decode_json(Envelope, message.body).data)
    if data.purchase_id != fixed_purchase_id():
        raise AssertionError(
            f"the message's purchase_id is {data.purchase_id}, want {fixed_purchase_id()}"
        )
    extra = queue.take()
    if extra is not None:
        raise AssertionError(
            f"{queue.name} held a second message: {extra.body[:300]!r}"
        )


@then("the message went to fennel.events with routing key purchase.submitted")
def message_route(context):
    m = context.message
    if (m.exchange, m.routing_key) != (settings.EVENTS_EXCHANGE, "purchase.submitted"):
        raise AssertionError(
            f"the message went to {m.exchange!r} with {m.routing_key!r}"
        )


@then(
    "the message is persistent JSON of type purchase.submitted, with the envelope id as its message id"
)
def message_properties(context):
    message_properties_of(context.message, "purchase.submitted")


def message_properties_of(m: broker.Message, event: str) -> None:
    envelope = decode_json(Envelope, m.body)
    p = m.properties
    got = (p.delivery_mode, p.content_type, p.type, p.message_id)
    want = (2, "application/json", event, envelope.id)
    if got != want:
        raise AssertionError(
            f"delivery_mode, content_type, type and message_id are {got}, want {want}"
        )


@then(
    "the message's envelope holds exactly id, type, occurred_at, version and data, of type purchase.submitted, version 1, at or after the checkout"
)
def message_envelope(context):
    started = context.checkout_started
    raw = context.message.json()
    if sorted(raw) != ["data", "id", "occurred_at", "type", "version"]:
        raise AssertionError(f"the envelope's fields are {sorted(raw)}")
    envelope = decode_json(Envelope, context.message.body)
    checks.uuidv7(envelope.id, "the envelope id")
    if envelope.type != "purchase.submitted" or envelope.version != 1:
        raise AssertionError(
            f"type {envelope.type!r} and version {envelope.version!r}, want purchase.submitted and 1"
        )
    occurred = checks.timestamp(envelope.occurred_at, "occurred_at")
    if occurred < started:
        raise AssertionError(
            f"occurred_at {envelope.occurred_at} is earlier than the checkout at {started:.6f}"
        )


def purchase_data(context) -> PurchaseSubmitted:
    return decode(PurchaseSubmitted, decode_json(Envelope, context.message.body).data)


@then("the message's data carries the fixed purchase_id")
def message_purchase_id(context):
    data = purchase_data(context)
    if data.purchase_id != fixed_purchase_id():
        raise AssertionError(
            f"data.purchase_id is {data.purchase_id}, want {fixed_purchase_id()}"
        )


@then("the message's lines copy the two SKUs of product's SkuBatch example")
def message_lines(context):
    data = purchase_data(context)
    batch = config.example("product.openapi.yaml", "SkuBatch")
    skus = {item["sku_id"]: item for item in batch["items"]}
    want_ids = [item["sku_id"] for item in batch["items"]]
    if [line.sku_id for line in data.lines] != want_ids:
        raise AssertionError(
            f"the lines' sku_ids are {[line.sku_id for line in data.lines]}, want {want_ids}"
        )
    if [line.shop_id for line in data.lines] != ["shop_42", "shop_7"]:
        raise AssertionError(
            f"the lines' shop_ids are {[line.shop_id for line in data.lines]}"
        )
    for line in data.lines:
        sku = skus[line.sku_id]
        got = (line.sku_code, line.name, line.unit_price, line.currency, line.shop_id)
        want = (
            sku["sku_code"],
            sku["name"],
            sku["price"]["amount"],
            sku["price"]["currency"],
            sku["shop_id"],
        )
        if got != want:
            raise AssertionError(
                f"line {line.sku_id} holds {got}, the SkuBatch example {want}"
            )
    first = purchase_raw_lines(context)[0]
    want_description = skus[data.lines[0].sku_id]["description"]
    if first["description"] != want_description:
        raise AssertionError(
            f"the first line's description is {first['description']!r}, want {want_description!r}"
        )


def purchase_raw_lines(context) -> list:
    return decode_json(Envelope, context.message.body).data["lines"]


@then("the message's shipping copies product's ShippingQuote example, in GBP")
def message_shipping(context):
    shipping = purchase_data(context).shipping
    quote = config.example("product.openapi.yaml", "ShippingQuote")
    if shipping.currency != "GBP":
        raise AssertionError(
            f"the shipping currency is {shipping.currency!r}, want GBP"
        )
    if shipping.total != quote["total"]["amount"] or shipping.total != "3.9500":
        raise AssertionError(
            f"the shipping total is {shipping.total!r}, want 3.9500 from the example"
        )
    got = [(line.sku_id, line.cost) for line in shipping.lines]
    want = [(line["sku_id"], line["cost"]["amount"]) for line in quote["lines"]]
    if len(want) != 2 or got != want:
        raise AssertionError(f"the shipping lines are {got}, want {want}")


@then("every amount in the message is a string with four decimal places")
def message_amounts(context):
    data = purchase_data(context)
    amounts = (
        [data.shipping.total]
        + [line.cost for line in data.shipping.lines]
        + [line.unit_price for line in data.lines]
    )
    if len(amounts) != 5:
        raise AssertionError(
            f"the message holds {len(amounts)} amounts, want 5: {amounts}"
        )
    for value in amounts:
        checks.amount(value, "an amount")


AMQP_SETTINGS = {
    "names a host at which nothing listens": lambda: (
        f"amqp://cart:{settings.BROKER_PASSWORDS['cart']}@product:5672"
    ),
    "holds the cart user with a wrong password": lambda: (
        "amqp://cart:wrong-password-acceptance@rabbitmq:5672"
    ),
}


@given("a cart container on the stack's network whose AMQP URL {setting}")
def cart_with_amqp_setting(context, setting):
    # product is on the run's network, and listens on 8080 only.
    start_cart(
        context,
        "cart",
        token=cart_token(),
        amqp_url=AMQP_SETTINGS[setting](),
        network=settings.run_network(),
    )
    wait_cart_healthz(context)


@given(
    "a cart container on the stack's network with the AMQP URL compose.yaml gives cart"
)
def cart_with_compose_amqp(context):
    url = config.environment(config.tree_config(), "cart", "FENNEL_CART_AMQP_URL")
    start_cart(
        context,
        "cart",
        token=cart_token(),
        amqp_url=url,
        network=settings.run_network(),
    )
    wait_cart_healthz(context)


@then("the checkout's reply does not hold the container's AMQP password")
def checkout_no_password(context):
    checks.absent(
        context.amqp_password,
        last(context, "checkout").text,
        "the checkout's reply",
        control="broker_unavailable",
    )


@then("a checkout on the container replies 202 within {seconds:d} seconds")
def checkout_container_202(context, seconds):
    reply = poll(
        lambda: checkout(fixed_cart_id(), base=container_base(context)),
        lambda r: r.status == 202,
        seconds,
    )
    record(context, "checkout", reply)
    checkout_fixed_reply(context)


@when("a client creates a cart and adds 2 of {sku} to the fixed cart")
def create_and_add(context, sku):
    record(context, "create", create())
    record(context, "add", add(fixed_cart_id(), SKUS[sku], 2))


@then("the create replied 201 with exactly the fixed cart id")
def create_fixed(context):
    reply = last(context, "create")
    checks.status(reply, 201)
    want = {"id": fixed_cart_id()}
    if reply.json() != want:
        raise AssertionError(f"the create replied {reply.text!r}, want {want}")


@then("no message reaches the test queue but the one a later checkout publishes")
def only_the_control(context):
    # The control: a checkout publishes one message. Had the create or the add
    # published one too, it would reach the queue before the control, and the
    # queue would receive two.
    queue = context.queues["purchase.submitted"]
    reply = checkout(fixed_cart_id())
    checks.status(reply, 202)
    expect_one(queue, lambda m: True, "message")
