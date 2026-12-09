"""Tests of decoding JSON into payload types, in support/payload.py."""

import json

import pytest

from support.events import Envelope, OrderAccepted, PurchaseSubmitted
from support.payload import DecodeError, decode, decode_json

ORDER_ACCEPTED = {
    "order_id": "019e8a3c-7f14-7b92-8d05-6c1a9e3f2b57",
    "purchase_id": "019e8a3c-7f14-7b92-8d05-6c1a9e3f2b58",
    "shop_id": "shop_42",
    "accepted_at": "2026-12-07T10:20:30Z",
    "lines": [{"sku_id": "019df244-fa20-72b6-a1cf-300ff7354d1d", "quantity": 1}],
}


def test_decode_builds_the_type():
    data = decode(OrderAccepted, ORDER_ACCEPTED)
    assert data.shop_id == "shop_42"
    assert data.lines[0].quantity == 1


def test_decode_fails_naming_a_missing_field():
    body = {k: v for k, v in ORDER_ACCEPTED.items() if k != "purchase_id"}
    with pytest.raises(DecodeError, match="OrderAccepted: missing field 'purchase_id'"):
        decode(OrderAccepted, body)


def test_decode_fails_naming_a_missing_field_in_a_nested_type():
    body = dict(
        ORDER_ACCEPTED, lines=[{"sku_id": "019df244-fa20-72b6-a1cf-300ff7354d1d"}]
    )
    with pytest.raises(
        DecodeError, match=r"OrderAccepted.lines\[0\]: missing field 'quantity'"
    ):
        decode(OrderAccepted, body)


def test_decode_json_fails_naming_a_missing_field_of_an_event():
    text = json.dumps({"id": "x", "type": "order.accepted", "version": 1, "data": {}})
    with pytest.raises(DecodeError, match="Envelope: missing field 'occurred_at'"):
        decode_json(Envelope, text)


def test_decode_fails_on_a_value_of_another_type():
    body = dict(
        ORDER_ACCEPTED,
        lines=[{"sku_id": "019df244-fa20-72b6-a1cf-300ff7354d1d", "quantity": "1"}],
    )
    with pytest.raises(
        DecodeError, match=r"OrderAccepted.lines\[0\].quantity: want a JSON integer"
    ):
        decode(OrderAccepted, body)


def test_decode_does_not_take_a_boolean_for_an_integer():
    text = json.dumps(
        {"id": "x", "type": "t", "occurred_at": "o", "version": True, "data": {}}
    )
    with pytest.raises(DecodeError, match="Envelope.version: want a JSON integer"):
        decode_json(Envelope, text)


def test_decode_fails_naming_a_missing_field_two_levels_down():
    body = {
        "purchase_id": "p",
        "user_id": "u",
        "delivery_address": {},
        "shipping": {"currency": "GBP", "total": "3.9500", "lines": [{"sku_id": "s"}]},
        "lines": [],
    }
    with pytest.raises(
        DecodeError,
        match=r"PurchaseSubmitted.shipping.lines\[0\]: missing field 'cost'",
    ):
        decode(PurchaseSubmitted, body)


def test_decode_json_fails_on_a_body_that_is_not_json():
    with pytest.raises(DecodeError, match="the body is not JSON"):
        decode_json(Envelope, "not json")
