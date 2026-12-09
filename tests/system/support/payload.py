"""Decoding JSON into payload types.

A payload type is a frozen dataclass. decode() builds one from parsed JSON and
fails, naming the field, when the JSON lacks a field the type names or holds a
value of another type there. A field the type does not name is ignored. Steps
read the values a check depends on through a payload type, so a missing field
fails the step rather than reading as a default.
"""

import dataclasses
import json
import types
import typing
from typing import Any, TypeVar

T = TypeVar("T")


class DecodeError(AssertionError):
    """JSON that does not fit a payload type."""


def decode(cls: type[T], value: Any, path: str | None = None) -> T:
    """Builds the payload type CLS from VALUE, parsed JSON."""
    path = path or cls.__name__
    if not isinstance(value, dict):
        raise DecodeError(f"{path}: want a JSON object, got {_kind(value)}")
    hints = typing.get_type_hints(cls)
    fields = {}
    for field in dataclasses.fields(cls):
        if field.name not in value:
            raise DecodeError(f"{path}: missing field '{field.name}'")
        fields[field.name] = _convert(
            hints[field.name], value[field.name], f"{path}.{field.name}"
        )
    return cls(**fields)


def decode_json(cls: type[T], text: str | bytes) -> T:
    """Parses TEXT as JSON and builds the payload type CLS from it."""
    try:
        value = json.loads(text)
    except ValueError as e:
        raise DecodeError(
            f"{cls.__name__}: the body is not JSON: {e}: {text[:300]!r}"
        ) from None
    return decode(cls, value)


def _convert(tp: Any, value: Any, path: str) -> Any:
    if dataclasses.is_dataclass(tp):
        return decode(tp, value, path)
    origin = typing.get_origin(tp)
    if origin in (typing.Union, types.UnionType):
        args = typing.get_args(tp)
        if value is None and type(None) in args:
            return None
        (inner,) = [a for a in args if a is not type(None)]
        return _convert(inner, value, path)
    if origin is list:
        (item,) = typing.get_args(tp)
        if not isinstance(value, list):
            raise DecodeError(f"{path}: want a JSON array, got {_kind(value)}")
        return [_convert(item, v, f"{path}[{i}]") for i, v in enumerate(value)]
    if origin is dict or tp is dict:
        if not isinstance(value, dict):
            raise DecodeError(f"{path}: want a JSON object, got {_kind(value)}")
        return value
    if tp is Any:
        return value
    if tp is int:
        if not isinstance(value, int) or isinstance(value, bool):
            raise DecodeError(f"{path}: want a JSON integer, got {_kind(value)}")
        return value
    if tp in (str, bool):
        if not isinstance(value, tp):
            raise DecodeError(f"{path}: want a JSON {tp.__name__}, got {_kind(value)}")
        return value
    raise TypeError(f"{path}: decode does not handle the type {tp!r}")


def _kind(value: Any) -> str:
    return f"{type(value).__name__} {json.dumps(value)[:100]}"
