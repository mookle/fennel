"""HTTP calls to the services, with no Authorization header unless a step
gives a token."""

import json
from dataclasses import dataclass
from typing import Any

import requests

from support.payload import decode_json


@dataclass(frozen=True)
class Reply:
    """A reply, or status 0 when the request got none."""

    method: str
    url: str
    status: int
    headers: dict[str, str]
    text: str

    def header(self, name: str) -> str:
        """The value of the header NAME. It fails when the reply has none."""
        for key, value in self.headers.items():
            if key.lower() == name.lower():
                return value
        raise AssertionError(
            f"{self.method} {self.url} replied with no {name} header: {self.headers}"
        )

    def media_type(self) -> str:
        return self.header("Content-Type").split(";")[0].strip().lower()

    def json(self) -> Any:
        try:
            return json.loads(self.text)
        except ValueError:
            raise AssertionError(
                f"{self.method} {self.url} replied with a body that is not JSON: {self.text[:300]!r}"
            ) from None

    def decode(self, cls: type) -> Any:
        return decode_json(cls, self.text)

    def describe(self) -> str:
        return f"{self.method} {self.url} replied {self.status}: {self.text[:300]!r}"


def call(
    method: str,
    url: str,
    token: str | None = None,
    body: Any = None,
    timeout: float = 10,
) -> Reply:
    """Sends one request. With BODY it carries the JSON body; with TOKEN, the
    header Authorization: Bearer TOKEN."""
    session = requests.Session()
    # No proxy, and no credentials from a .netrc.
    session.trust_env = False
    headers = {}
    if token is not None:
        headers["Authorization"] = f"Bearer {token}"
    try:
        r = session.request(method, url, headers=headers, json=body, timeout=timeout)
    except requests.RequestException as e:
        return Reply(method, url, 0, {}, f"no reply: {e}")
    return Reply(method, url, r.status_code, dict(r.headers), r.text)
