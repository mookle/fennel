"""Steps about cart: its API, its containers, and the purchase.submitted it
publishes on checkout."""

from behave import given, then, when

from support import broker, checks, contracts, docker, scenario, services, settings
from support.events import (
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


# The API. A scenario names each user, and each name stands for a user id of
# the scenario's own.


def user(context, name: str) -> str:
    """The user id of the user NAME, which a Given step introduced."""
    if name not in context.users:
        raise AssertionError(f"no step introduced user {name}")
    return context.users[name]


@given("user {name} has no cart")
def user_without_cart(context, name):
    context.users[name] = services.new_user()


@given("user {name}'s cart holds {quantity:d} of shop {shop}'s SKU")
def user_with_cart(context, name, quantity, shop):
    context.users[name] = services.new_user()
    sku = services.shop_sku(shop)
    reply = services.add(
        settings.CART_URL, context.users[name], sku["sku_id"], quantity
    )
    assert_item(reply, sku, quantity)


@when("a client adds {quantity:d} of shop {shop}'s SKU to user {name}'s cart")
def adds_shop_sku(context, quantity, shop, name):
    sku_id = services.shop_sku(shop)["sku_id"]
    reply = services.add(settings.CART_URL, user(context, name), sku_id, quantity)
    record(context, "add", reply)


@when(
    "a client adds {quantity:d} of the SkuBatch example's missing SKU to user {name}'s cart"
)
def adds_missing_sku(context, quantity, name):
    batch = contracts.openapi_example("product.openapi.yaml", "SkuBatch")
    sku_id = batch["missing"][0]
    reply = services.add(settings.CART_URL, user(context, name), sku_id, quantity)
    record(context, "add", reply)


def assert_item(reply, sku: dict, quantity: int) -> None:
    """REPLY is 201, with the CartItem of SKU, an item of product's SkuBatch
    example: its sku_id, its shop_id and QUANTITY."""
    checks.status(reply, 201)
    checks.json_media_type(reply)
    item = reply.decode(CartItem)
    want = (sku["sku_id"], sku["shop_id"], quantity)
    if (item.sku_id, item.shop_id, item.quantity) != want:
        raise AssertionError(
            f"the add replied {reply.text!r}, want the SKU id {want[0]}, "
            f"the shop id {want[1]} and the quantity {want[2]}"
        )


@then(
    "the add replies 201 with shop {shop}'s SKU id, its shop id and the quantity {quantity:d}"
)
def add_replied(context, shop, quantity):
    assert_item(context.replies["add"], services.shop_sku(shop), quantity)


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


@when("a client adds an item to a user's cart on that container")
def adds_on_container(context):
    record(context, "add", services.add_item(base(context), services.new_user()))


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


@when("a client checks out a user's cart")
def checks_out(context):
    record(
        context, "checkout", services.checkout(settings.CART_URL, services.new_user())
    )


@when("a client checks out a user's cart on that container")
def checks_out_on_container(context):
    record(context, "checkout", services.checkout(base(context), services.new_user()))


@when("a client checks out user {name}'s cart")
def checks_out_user(context, name):
    record(
        context, "checkout", services.checkout(settings.CART_URL, user(context, name))
    )


@then("the checkout replies 202 with a lowercase UUIDv7 purchase_id")
def checkout_replied(context):
    reply = context.replies["checkout"]
    checks.status(reply, 202)
    context.purchase_id = reply.decode(CheckoutAccepted).purchase_id
    checks.uuidv7(context.purchase_id, "the purchase_id")


@then(
    "the checkout replies 202 with the purchase_id of cart's PurchaseSubmittedExample"
)
def checkout_replied_fixed(context):
    reply = context.replies["checkout"]
    checks.status(reply, 202)
    checks.json_media_type(reply)
    want = contracts.openapi_example("cart.openapi.yaml", "PurchaseSubmittedExample")[
        "purchase_id"
    ]
    got = reply.decode(CheckoutAccepted).purchase_id
    if got != want:
        raise AssertionError(f"the purchase_id is {got!r}, want {want!r}")
    context.purchase_id = want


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


@when("a client adds an item to a user's cart")
def adds_item(context):
    record(context, "add", services.add_item(settings.CART_URL, services.new_user()))
    checks.status(context.replies["add"], 201)


@then(
    "the only purchase.submitted the test queue receives is the one a later checkout publishes"
)
def only_the_checkout(context):
    # The control: a checkout publishes one purchase.submitted. Had the add
    # published one too, the queue would receive two.
    reply = services.checkout(settings.CART_URL, services.new_user())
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
        context, "checkout", services.checkout(settings.CART_URL, services.new_user())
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
    user_id = services.new_user()
    for shop, quantity in context.added.items():
        sku_id = services.shop_sku(shop)["sku_id"]
        reply = services.add(settings.CART_URL, user_id, sku_id, quantity)
        checks.status(reply, 201)
    record(context, "checkout", services.checkout(settings.CART_URL, user_id))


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
