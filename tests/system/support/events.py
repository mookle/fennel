"""The payload types more than one feature reads: the event envelope, the data
of each event (contracts/events.md), and the JSON bodies of the HTTP replies
(contracts/*.openapi.yaml). Each names the fields its schema requires."""

from dataclasses import dataclass
from typing import Any


@dataclass(frozen=True)
class Envelope:
    id: str
    type: str
    occurred_at: str
    version: int
    data: dict[str, Any]


@dataclass(frozen=True)
class PurchaseLine:
    sku_id: str
    shop_id: str
    sku_code: str
    name: str
    unit_price: str
    currency: str
    quantity: int


@dataclass(frozen=True)
class ShippingLine:
    sku_id: str
    cost: str


@dataclass(frozen=True)
class Shipping:
    currency: str
    total: str
    lines: list[ShippingLine]


@dataclass(frozen=True)
class PurchaseSubmitted:
    purchase_id: str
    user_id: str
    delivery_address: dict[str, Any]
    shipping: Shipping
    lines: list[PurchaseLine]


@dataclass(frozen=True)
class OrderLine:
    sku_id: str
    quantity: int


@dataclass(frozen=True)
class OrderAccepted:
    order_id: str
    purchase_id: str
    shop_id: str
    accepted_at: str
    lines: list[OrderLine]


@dataclass(frozen=True)
class CartCreated:
    id: str


@dataclass(frozen=True)
class CartItem:
    sku_id: str
    quantity: int


@dataclass(frozen=True)
class CheckoutAccepted:
    purchase_id: str


@dataclass(frozen=True)
class Error:
    code: str
    message: str


@dataclass(frozen=True)
class Product:
    id: str
    shop_id: str


@dataclass(frozen=True)
class ProductPage:
    items: list[Product]


@dataclass(frozen=True)
class ResolvedSku:
    sku_id: str
    available_quantity: int


@dataclass(frozen=True)
class SkuBatch:
    items: list[ResolvedSku]
    missing: list[str]
