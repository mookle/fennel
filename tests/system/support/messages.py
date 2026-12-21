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


def purchase_submitted_with_other_lines(purchase_id: str) -> dict[str, Any]:
    """The purchase.submitted example, with a new envelope id, PURCHASE_ID as
    its purchase_id, and lines other than the example's: each quantity is one
    more, and a line of a shop the example lacks, with an SKU of its own and
    its shipping entry, follows them."""
    message = purchase_submitted()
    data = message["data"]
    data["purchase_id"] = purchase_id
    for line in data["lines"]:
        line["quantity"] += 1
    extra = copy.deepcopy(data["lines"][0])
    extra["sku_id"] = new_id()
    extra["shop_id"] = "shop_other"
    data["lines"].append(extra)
    data["shipping"]["lines"].append({"sku_id": extra["sku_id"], "cost": "0.0000"})
    return message


def order_accepted() -> dict[str, Any]:
    """The order.accepted example, with a new envelope id, order_id and
    purchase_id."""
    message = copy.deepcopy(contracts.event_example("order.accepted"))
    message["id"] = new_id()
    message["data"]["order_id"] = new_id()
    message["data"]["purchase_id"] = new_id()
    return message


def order_accepted_with(lines: list[tuple[str, int]]) -> dict[str, Any]:
    """The order.accepted example, with a new envelope id, order_id and
    purchase_id, and LINES as its lines, each an sku_id and a quantity."""
    message = order_accepted()
    message["data"]["lines"] = [
        {"sku_id": sku_id, "quantity": quantity} for sku_id, quantity in lines
    ]
    return message
