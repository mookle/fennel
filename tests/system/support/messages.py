"""The valid messages a scenario publishes, built from the example message of
each event in contracts/events.md. Each gets ids of its own, so a scenario
finds what follows from its message by those ids."""

import copy
import os
import time
from typing import Any

from support import contracts


def new_id() -> str:
    """A fresh lowercase UUIDv7."""
    b = bytearray(int(time.time() * 1000).to_bytes(6, "big") + os.urandom(10))
    b[6] = (b[6] & 0x0F) | 0x70
    b[8] = (b[8] & 0x3F) | 0x80
    h = b.hex()
    return f"{h[:8]}-{h[8:12]}-{h[12:16]}-{h[16:20]}-{h[20:]}"


def purchase_submitted() -> dict[str, Any]:
    """The purchase.submitted example, with a new envelope id and a new
    purchase_id."""
    message = copy.deepcopy(contracts.event_example("purchase.submitted"))
    message["id"] = new_id()
    message["data"]["purchase_id"] = new_id()
    return message


def order_accepted() -> dict[str, Any]:
    """The order.accepted example, with a new envelope id, order_id and
    purchase_id."""
    message = copy.deepcopy(contracts.event_example("order.accepted"))
    message["id"] = new_id()
    message["data"]["order_id"] = new_id()
    message["data"]["purchase_id"] = new_id()
    return message
