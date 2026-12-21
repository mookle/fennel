"""Steps about the broker: test queues, and the messages a service cannot
handle."""

import json
import uuid

from behave import given, then, when

from support import broker, messages, scenario, settings
from support.watch import wait_for


@given("a test queue bound to {exchange} with routing key {key}")
def test_queue(context, exchange, key):
    context.queues[key] = broker.TestQueue(scenario.amqp(context), exchange, key)


def not_json() -> tuple[str, str | None]:
    return f"not json {uuid.uuid4()}", None


def another_type() -> tuple[str, str | None]:
    message = messages.purchase_submitted()
    message["type"] = "purchase.cancelled"
    return json.dumps(message), message["data"]["purchase_id"]


def no_lines() -> tuple[str, str | None]:
    message = messages.purchase_submitted()
    del message["data"]["lines"]
    return json.dumps(message), message["data"]["purchase_id"]


def line_without_shop() -> tuple[str, str | None]:
    message = messages.purchase_submitted()
    del message["data"]["lines"][0]["shop_id"]
    return json.dumps(message), message["data"]["purchase_id"]


def no_ids() -> tuple[str, str | None]:
    message = messages.order_accepted()
    del message["data"]["order_id"]
    del message["data"]["purchase_id"]
    return json.dumps(message), None


def accepted_no_lines() -> tuple[str, str | None]:
    message = messages.order_accepted()
    del message["data"]["lines"]
    return json.dumps(message), None


def accepted_quantity_zero() -> tuple[str, str | None]:
    message = messages.order_accepted()
    message["data"]["lines"][0]["quantity"] = 0
    return json.dumps(message), None


def accepted_sku_twice() -> tuple[str, str | None]:
    message = messages.order_accepted()
    lines = message["data"]["lines"]
    lines.append(dict(lines[0], quantity=lines[0]["quantity"] + 1))
    return json.dumps(message), None


def accepted_order_id_not_uuid() -> tuple[str, str | None]:
    message = messages.order_accepted()
    message["data"]["order_id"] = f"order-{uuid.uuid4().hex}"
    return json.dumps(message), None


# Each message a service cannot handle: its body, unique to the scenario, and
# the purchase_id it carries, if any.
UNHANDLED = {
    "a message that is not JSON": not_json,
    "a message of another type": another_type,
    "a purchase.submitted with no lines": no_lines,
    "a purchase.submitted whose line has no shop_id": line_without_shop,
    "an order.accepted with no order_id or purchase_id": no_ids,
    "an order.accepted with no lines": accepted_no_lines,
    "an order.accepted whose line has a quantity of 0": accepted_quantity_zero,
    "an order.accepted whose lines name one sku_id twice": accepted_sku_twice,
    "an order.accepted whose order_id is not a UUID": accepted_order_id_not_uuid,
}


@when("{message} is published to fennel.events with routing key {key}")
def publish_unhandled(context, message, key):
    body, purchase_id = UNHANDLED[message]()
    context.unhandled = body
    context.purchase_id = purchase_id
    broker.publish(scenario.amqp(context), settings.EVENTS_EXCHANGE, key, body)


@then("the message reaches {queue}.dead-letter")
def reaches_dead_letter(context, queue):
    wait_for(
        broker.DeadLetterQueue(scenario.amqp(context), queue),
        lambda m: m.body.decode(errors="replace") == context.unhandled,
        "the message",
    )
