"""Steps about cart: its API, its containers, and the purchase.submitted it
publishes on checkout."""

from dataclasses import dataclass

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
from support.watch import StartingWith, expect_none_before, expect_one, poll, wait_for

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


def add_to_cart(base: str, user_id: str, shop: str, quantity: int) -> None:
    """Adds QUANTITY of shop SHOP's SKU to the cart of USER_ID, on the cart at
    BASE, and checks that the cart then holds QUANTITY of it."""
    sku = services.shop_sku(shop)
    assert_item(services.add(base, user_id, sku["sku_id"], quantity), sku, quantity)


def add_to_run_cart(context, user_id: str, shop: str, quantity: int) -> None:
    """Adds QUANTITY of shop SHOP's SKU to the cart of USER_ID on the run's
    cart, which holds none of it yet, and records the line."""
    held = context.held.setdefault(user_id, {})
    if shop in held:
        raise AssertionError(f"the cart already holds shop {shop}'s SKU")
    add_to_cart(settings.CART_URL, user_id, shop, quantity)
    held[shop] = quantity


@given("user {name}'s cart holds {quantity:d} of shop {shop}'s SKU")
def user_with_cart(context, name, quantity, shop):
    context.users[name] = services.new_user()
    add_to_run_cart(context, context.users[name], shop, quantity)


@given("user {name}'s cart also holds {quantity:d} of shop {shop}'s SKU")
def user_cart_also(context, name, quantity, shop):
    add_to_run_cart(context, user(context, name), shop, quantity)


@given("user {name}'s cart on that container holds {quantity:d} of shop {shop}'s SKU")
def user_with_cart_on_container(context, name, quantity, shop):
    context.users[name] = services.new_user()
    add_to_cart(base(context), context.users[name], shop, quantity)


@given("user {name}'s cart holds more of shop {shop}'s SKU than product has available")
def user_with_too_many(context, name, shop):
    available = services.stock(services.read_stock())[shop]
    context.users[name] = services.new_user()
    add_to_run_cart(context, context.users[name], shop, available + 1)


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


@when("a client checks out user {name}'s cart on that container")
def checks_out_user_on_container(context, name):
    record(context, "checkout", services.checkout(base(context), user(context, name)))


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


@then(
    "its lines are the lines of user {name}'s cart, each with the fields of its SKU in product's SkuBatch example"
)
def lines_of_cart(context, name):
    want = []
    for shop, quantity in sorted(context.held[user(context, name)].items()):
        sku = services.shop_sku(shop)
        line = {
            "sku_id": sku["sku_id"],
            "shop_id": sku["shop_id"],
            "sku_code": sku["sku_code"],
            "name": sku["name"],
            "unit_price": sku["price"]["amount"],
            "currency": sku["price"]["currency"],
            "quantity": quantity,
        }
        # description is optional in both schemas: a line carries it when the
        # SKU has one, and not otherwise.
        if "description" in sku:
            line["description"] = sku["description"]
        want.append(line)
    described = {"description" in line for line in want}
    if described != {True, False}:
        raise AssertionError(
            "the cart does not hold an SKU with a description and one without, "
            "so the check proves nothing for description"
        )
    raw = decode_json(Envelope, context.submitted.body).data["lines"]
    got = sorted(raw, key=lambda line: line["sku_id"])
    want.sort(key=lambda line: line["sku_id"])
    if got != want:
        raise AssertionError(f"the lines are {got}, want {want}")


@then("its user_id is user {name}'s, and its delivery address is the placeholder")
def user_and_address(context, name):
    data = purchase_data(context.submitted)
    if data.user_id != user(context, name):
        raise AssertionError(
            f"the user_id is {data.user_id!r}, want {user(context, name)!r}"
        )
    # The placeholder is the address of the example message in
    # contracts/events.md.
    want = contracts.event_example("purchase.submitted")["data"]["delivery_address"]
    if data.delivery_address != want:
        raise AssertionError(
            f"the delivery address is {data.delivery_address}, want {want}"
        )


@then(
    "its shipping is zero in the lines' currency, with one line for each SKU of the cart"
)
def shipping_zero(context):
    data = purchase_data(context.submitted)
    currencies = {line.currency for line in data.lines}
    if len(currencies) != 1:
        raise AssertionError(f"the lines carry the currencies {sorted(currencies)}")
    got = (
        data.shipping.currency,
        data.shipping.total,
        sorted((line.sku_id, line.cost) for line in data.shipping.lines),
    )
    want = (
        currencies.pop(),
        "0.0000",
        sorted((services.shop_sku(shop)["sku_id"], "0.0000") for shop in ("A", "B")),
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
    context.users["the client's"] = services.new_user()
    record(
        context,
        "add",
        services.add_item(settings.CART_URL, context.users["the client's"]),
    )
    checks.status(context.replies["add"], 201)


@then(
    "the only purchase.submitted the test queue receives is the one a later checkout of the cart publishes"
)
def only_the_checkout(context):
    # The control: a checkout of the cart publishes one purchase.submitted.
    # Had the add published one too, the queue would receive two.
    reply = services.checkout(settings.CART_URL, user(context, "the client's"))
    checks.status(reply, 202)
    expect_one(
        context.queues["purchase.submitted"],
        lambda m: m.routing_key == "purchase.submitted",
        "purchase.submitted",
    )


@then(
    "the next purchase.submitted the test queue receives has that purchase_id, and holds only {quantity:d} of shop {shop}'s SKU"
)
def next_submitted(context, quantity, shop):
    # Every purchase.submitted a checkout before it published has already
    # reached the test queue, so a publish by the checkout that replied 404
    # would arrive first.
    found = wait_for(
        context.queues["purchase.submitted"],
        lambda m: m.routing_key == "purchase.submitted",
        "purchase.submitted",
    )
    data = purchase_data(found)
    if data.purchase_id != context.purchase_id:
        raise AssertionError(
            f"the next purchase.submitted has the purchase_id {data.purchase_id}, "
            f"want {context.purchase_id}"
        )
    sku_id = services.shop_sku(shop)["sku_id"]
    got = [(line.sku_id, line.quantity) for line in data.lines]
    if got != [(sku_id, quantity)]:
        raise AssertionError(
            f"the lines' SKU ids and quantities are {got}, want {[(sku_id, quantity)]}"
        )


@then(
    "the test queue receives no purchase.submitted before the one a checkout of user {name}'s cart publishes"
)
def none_before_checkout(context, name):
    # The control: a checkout of another cart, which reaches the test queue
    # after anything the refused checkout published.
    reply = services.checkout(settings.CART_URL, user(context, name))
    checks.status(reply, 202)
    purchase_id = reply.decode(CheckoutAccepted).purchase_id
    checks.uuidv7(purchase_id, "the control's purchase_id")
    expect_none_before(
        context.queues["purchase.submitted"],
        lambda m: (
            m.routing_key == "purchase.submitted"
            and purchase_data(m).purchase_id != purchase_id
        ),
        submitted(purchase_id),
        "a purchase.submitted of the refused checkout",
        f"the purchase.submitted of user {name}'s checkout",
    )


@dataclass(frozen=True)
class ErrorDetails:
    """An error reply whose details the step reads (contracts/cart.openapi.yaml,
    Error)."""

    details: list[str]


@then("the checkout's details list only the id of shop {shop}'s SKU")
def checkout_details(context, shop):
    reply = context.replies["checkout"]
    got = reply.decode(ErrorDetails).details
    want = [services.shop_sku(shop)["sku_id"]]
    if got != want:
        raise AssertionError(f"the details are {got}, want {want}: {reply.text!r}")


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
    # A checkout needs a cart, which the user's first add creates.
    user_id = services.new_user()
    add_to_cart(settings.CART_URL, user_id, "A", services.ITEM_QUANTITY)
    record(context, "checkout", services.checkout(settings.CART_URL, user_id))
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
