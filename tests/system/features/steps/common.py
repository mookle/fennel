"""Steps any feature uses: a service's health, and the last reply."""

from behave import then, when

from support import checks, http, settings
from support.watch import poll

SERVICE_URLS = {
    "cart": settings.CART_URL,
    "order": settings.ORDER_URL,
    "product": settings.PRODUCT_URL,
}


@when(
    "a client with no credentials asks {service} for its health, waiting up to {seconds:d} seconds for a 200"
)
def ask_health(context, service, seconds):
    url = SERVICE_URLS[service] + "/healthz"
    context.reply = poll(
        lambda: http.call("GET", url), lambda r: r.status == 200, seconds
    )


@then("the reply has status {status:d}")
def reply_status(context, status):
    checks.status(context.reply, status)


@then("the reply is JSON")
def reply_is_json(context):
    checks.json_media_type(context.reply)


@then("the reply body is exactly {body}")
def reply_body(context, body):
    if context.reply.text != body:
        raise AssertionError(f"the body is {context.reply.text!r}, want {body!r}")
