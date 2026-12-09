"""Checks more than one step module makes: wire formats compared as exact
strings, and replies held to an exact status."""

import re
from datetime import UTC, datetime

from support.http import Reply

UUIDV7 = re.compile(
    r"^[0-9a-f]{8}-[0-9a-f]{4}-7[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}$"
)
RFC3339_UTC = re.compile(r"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?Z$")
AMOUNT = re.compile(r"^-?\d+\.\d{4}$")


def status(reply: Reply, want: int) -> None:
    if reply.status != want:
        raise AssertionError(f"want status {want}; {reply.describe()}")


def json_media_type(reply: Reply) -> None:
    """The media type is application/json; a parameter such as charset is
    allowed."""
    if reply.media_type() != "application/json":
        raise AssertionError(
            f"Content-Type is {reply.header('Content-Type')!r}, want application/json; {reply.describe()}"
        )


def uuidv7(value: str, what: str) -> None:
    if not UUIDV7.match(value):
        raise AssertionError(f"{what} is {value!r}, want a lowercase UUIDv7")


def timestamp(value: str, what: str) -> float:
    """VALUE, an RFC 3339 UTC timestamp, in seconds since the epoch."""
    if not RFC3339_UTC.match(value):
        raise AssertionError(f"{what} is {value!r}, want an RFC 3339 UTC timestamp")
    whole = (
        datetime.strptime(value[:19], "%Y-%m-%dT%H:%M:%S")
        .replace(tzinfo=UTC)
        .timestamp()
    )
    fraction = re.search(r"\.(\d+)Z$", value)
    return whole + (float("0." + fraction.group(1)) if fraction else 0.0)


def amount(value: str, what: str) -> None:
    if not AMOUNT.match(value):
        raise AssertionError(
            f"{what} is {value!r}, want a decimal string with four decimal places"
        )


def absent(needle: str, haystack: str, what: str, control: str) -> None:
    """NEEDLE does not appear in HAYSTACK. A needle that is empty would match
    nothing, so it fails, and so does a HAYSTACK without CONTROL, a text it
    must hold, since the same probe would then prove nothing."""
    if not needle.strip():
        raise AssertionError(f"no value to look for in {what}")
    if not control or control not in haystack:
        raise AssertionError(
            f"{what} does not hold the control {control!r}, so its search proves nothing: {haystack[-500:]!r}"
        )
    if needle in haystack:
        raise AssertionError(f"{what} contains {needle!r}")
