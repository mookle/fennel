"""Steps about cart: its API, its containers, and the purchase.submitted it
publishes on checkout."""

from behave import given, then, when

from support import broker, checks, contracts, docker, scenario, services, settings
from support.events import (
    CartCreated,
    CartItem,
    CheckoutAccepted,
    Envelope,
    Error,
    PurchaseSubmitted,
)
from support.payload import decode, decode_json
from support.watch import StartingWith, expect_one, poll

# What cart logs when its call to product fails.
PRODUCT_CALL_FAILED = "product batchGet failed"


def record(context, kind: str, reply) -> None:
    context.replies[kind] = reply


def base(context) -> str:
    """The run's cart, or the scenario's own cart container once it has one."""
    if context.container is not None:
        return context.container.base()
    return settings.CART_URL


# The API.


@when("a client creates a cart")
def creates_cart(context):
    record(context, "create", services.create_cart(settings.CART_URL))


@then("the create replies 201 with a lowercase UUIDv7 id")
def create_replied(context):
    reply = context.replies["create"]
    checks.status(reply, 201)
    checks.uuidv7(reply.decode(CartCreated).id, "the cart id")


@when("a client adds an item to that cart")
def adds_to_that_cart(context):
    cart_id = context.replies["create"].decode(CartCreated).id
    record(context, "add", services.add_item(settings.CART_URL, cart_id))


@then("the add replies 201 with the SKU id and the quantity the client sent")
def add_replied(context):
    reply = context.replies["add"]
    checks.status(reply, 201)
    item = reply.decode(CartItem)
    want = (services.item_sku_id(), services.ITEM_QUANTITY)
    if (item.sku_id, item.quantity) != want:
        raise AssertionError(
            f"the add replied {reply.text!r}, want the SKU id and quantity {want}"
        )


@then("the {kind} replies {status:d} with the error code {code}")
def error_reply(context, kind, status, code):
    reply = context.replies[kind]
    checks.status(reply, status)
    checks.json_media_type(reply)
    error = reply.decode(Error)
    if error.code != code:
        raise AssertionError(
            f"the error code is {error.code!r}, want {code!r}: {reply.text!r}"
        )


# A cart container whose call to product fails (Outcome 2).

PRODUCT_FAILURES = {
    # The run's product, which refuses a token it does not hold.
    "carries a token product refuses": lambda: (
        settings.PRODUCT_URL_FOR_CART,
        services.secret(),
    ),
    # Port 1 of the container itself, at which nothing listens.
    "goes to a URL at which nothing listens": lambda: (
        "http://127.0.0.1:1/v1",
        settings.CART_TOKEN,
    ),
}


@given("a cart container of the scenario's own whose call to product {fails}")
def cart_product_fails(context, fails):
    url, token = PRODUCT_FAILURES[fails]()
    context.sent_token = token
    services.start(
        context,
        "cart",
        settings.BROKER_PASSWORDS["cart"],
        env={"FENNEL_CART_PRODUCT_URL": url, "FENNEL_CART_PRODUCT_TOKEN": token},
    )


@when("a client adds an item to a cart on that container")
def adds_on_container(context):
    record(
        context,
        "add",
        services.add_item(base(context), services.new_cart(base(context))),
    )


@then(
    "the add's reply holds neither the token product accepts from cart nor the token the container sent"
)
def add_holds_no_token(context):
    reply = context.replies["add"]
    for token in (settings.CART_TOKEN, context.sent_token):
        checks.absent(
            token, reply.text, "the add's reply", control="product_unavailable"
        )


@then(
    "the container's log reports the failed call to product, and does not hold the token it sent"
)
def log_holds_no_token(context):
    name = context.container.name
    log = poll(
        lambda: docker.logs(name),
        lambda out: PRODUCT_CALL_FAILED in out,
        settings.EVENT_TIMEOUT,
    )
    checks.absent(
        context.sent_token, log, "the container's log", control=PRODUCT_CALL_FAILED
    )


# Checkout and purchase.submitted.


@when("a client checks out a cart")
def checks_out(context):
    record(
        context,
        "checkout",
        services.checkout(settings.CART_URL, services.new_cart(settings.CART_URL)),
    )


@when("a client checks out a cart on that container")
def checks_out_on_container(context):
    record(
        context,
        "checkout",
        services.checkout(base(context), services.new_cart(base(context))),
    )


@then("the checkout replies 202 with a lowercase UUIDv7 purchase_id")
def checkout_replied(context):
    reply = context.replies["checkout"]
    checks.status(reply, 202)
    context.purchase_id = reply.decode(CheckoutAccepted).purchase_id
    checks.uuidv7(context.purchase_id, "the purchase_id")


def purchase_data(message: broker.Message) -> PurchaseSubmitted:
    return decode(PurchaseSubmitted, decode_json(Envelope, message.body).data)


def submitted(purchase_id: str):
    """Matches a purchase.submitted whose data.purchase_id is PURCHASE_ID."""
    if not purchase_id:
        raise AssertionError("no purchase_id to match")

    def match(message: broker.Message) -> bool:
        return (
            message.routing_key == "purchase.submitted"
            and purchase_data(message).purchase_id == purchase_id
        )

    return match


@then(
    "the test queue already holds the purchase.submitted with that purchase_id, and receives no other"
)
def already_in_queue(context):
    queue = context.queues["purchase.submitted"]
    first = queue.take()
    if first is None:
        raise AssertionError(f"{queue.name} held no message when the 202 arrived")
    if not submitted(context.purchase_id)(first):
        raise AssertionError(
            f"{queue.name} held another message when the 202 arrived: {first.body[:300]!r}"
        )
    expect_one(
        StartingWith(first, queue),
        lambda m: m.routing_key == "purchase.submitted",
        "purchase.submitted",
    )


@then("exactly one purchase.submitted with that purchase_id reaches the test queue")
def one_submitted(context):
    context.submitted = expect_one(
        context.queues["purchase.submitted"],
        submitted(context.purchase_id),
        "purchase.submitted with the purchase_id",
    )


@then("its lines match product's SkuBatch example")
def lines_match(context):
    batch = contracts.openapi_example("product.openapi.yaml", "SkuBatch")
    want = []
    for item in batch["items"]:
        line = {
            "sku_id": item["sku_id"],
            "shop_id": item["shop_id"],
            "sku_code": item["sku_code"],
            "name": item["name"],
            "unit_price": item["price"]["amount"],
            "currency": item["price"]["currency"],
        }
        # description is optional in both schemas: a line carries it when the
        # SKU has one, and not otherwise.
        if "description" in item:
            line["description"] = item["description"]
        want.append(line)
    if not any("description" in line for line in want):
        raise AssertionError(
            "no SKU in the SkuBatch example has a description, so the check proves nothing for it"
        )
    raw = decode_json(Envelope, context.submitted.body).data["lines"]
    got = [{k: v for k, v in line.items() if k != "quantity"} for line in raw]
    if got != want:
        raise AssertionError(f"the lines are {got}, want {want}")


@then("its shipping matches product's ShippingQuote example")
def shipping_matches(context):
    shipping = purchase_data(context.submitted).shipping
    quote = contracts.openapi_example("product.openapi.yaml", "ShippingQuote")
    got = (
        shipping.currency,
        shipping.total,
        [(line.sku_id, line.cost) for line in shipping.lines],
    )
    want = (
        quote["total"]["currency"],
        quote["total"]["amount"],
        [(line["sku_id"], line["cost"]["amount"]) for line in quote["lines"]],
    )
    if got != want:
        raise AssertionError(f"the shipping is {got}, want {want}")


@then("every amount in it is a string with four decimal places")
def amounts(context):
    data = purchase_data(context.submitted)
    values = (
        [data.shipping.total]
        + [line.cost for line in data.shipping.lines]
        + [line.unit_price for line in data.lines]
    )
    for value in values:
        checks.amount(value, "an amount")


@when("a client creates a cart and adds an item to it")
def creates_and_adds(context):
    cart_id = services.new_cart(settings.CART_URL)
    record(context, "add", services.add_item(settings.CART_URL, cart_id))
    checks.status(context.replies["add"], 201)


@then(
    "the only purchase.submitted the test queue receives is the one a later checkout publishes"
)
def only_the_checkout(context):
    # The control: a checkout publishes one purchase.submitted. Had the
    # create or the add published one too, the queue would receive two.
    reply = services.checkout(settings.CART_URL, services.new_cart(settings.CART_URL))
    checks.status(reply, 202)
    expect_one(
        context.queues["purchase.submitted"],
        lambda m: m.routing_key == "purchase.submitted",
        "purchase.submitted",
    )


@then("the checkout's reply does not hold the container's broker password")
def checkout_holds_no_password(context):
    checks.absent(
        context.container.password,
        context.replies["checkout"].text,
        "the checkout's reply",
        control="broker_unavailable",
    )


# cart's work after the broker closes its connection (Outcome 11).


@then("a checkout on cart replies 202 and publishes its purchase.submitted")
def checkout_works(context):
    queue = broker.TestQueue(
        scenario.amqp(context), settings.EVENTS_EXCHANGE, "purchase.submitted"
    )
    context.queues["purchase.submitted"] = queue
    record(
        context,
        "checkout",
        services.checkout(settings.CART_URL, services.new_cart(settings.CART_URL)),
    )
    checkout_replied(context)
    one_submitted(context)


# The demo flow (features/demo-flow.feature).


@when(
    "a client adds {quantity_a:d} of shop A's SKU and {quantity_b:d} of shop B's SKU "
    "to a cart and checks it out"
)
def demo_flow(context, quantity_a, quantity_b):
    # The quantity the client adds of the SKU of each shop.
    context.added = {"A": quantity_a, "B": quantity_b}
    cart_id = services.new_cart(settings.CART_URL)
    for shop, quantity in context.added.items():
        sku_id = services.shop_sku(shop)["sku_id"]
        reply = services.add(settings.CART_URL, cart_id, sku_id, quantity)
        checks.status(reply, 201)
    record(context, "checkout", services.checkout(settings.CART_URL, cart_id))


@then("its lines are the SKUs and quantities the client added, each with its shop")
def lines_added(context):
    got = sorted(
        (line.sku_id, line.shop_id, line.quantity)
        for line in purchase_data(context.submitted).lines
    )
    want = services.shop_lines(context.added)
    if got != want:
        raise AssertionError(
            f"the lines' SKU ids, shop ids and quantities are {got}, want {want}"
        )
