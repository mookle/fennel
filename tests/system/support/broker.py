"""The broker, as the suite sees it: over AMQP as dev, through the management
API, and through rabbitmqctl in the rabbitmq container.

A scenario observes the broker through test queues of its own. A test queue
is exclusive and server-named, declared as dev over the scenario's AMQP
connection and bound to the exchange it watches, so the broker deletes it
when the connection closes at the end of the scenario.
"""

import json
import time
import urllib.parse
from dataclasses import dataclass
from typing import Any

import pika
import requests

from support import docker
from support.settings import (
    AMQP_HOST,
    AMQP_PORT,
    BROKER_PASSWORDS,
    DEV_USER,
    MANAGEMENT_URL,
)


@dataclass(frozen=True)
class Message:
    """A message as a test queue received it."""

    exchange: str
    routing_key: str
    properties: pika.BasicProperties
    body: bytes

    def json(self) -> Any:
        return json.loads(self.body)

    def x_death_reason(self) -> str:
        headers = self.properties.headers
        if headers is None:
            raise AssertionError(f"the message has no headers: {self.body[:200]!r}")
        (first, *_) = headers["x-death"]
        return (
            first["reason"].decode()
            if isinstance(first["reason"], bytes)
            else first["reason"]
        )


def connect(
    user: str = DEV_USER, password: str | None = None
) -> pika.BlockingConnection:
    """Opens an AMQP connection to the run's broker. Heartbeats are off, so the
    connection survives a step that keeps the suite away from it for a while."""
    credentials = pika.PlainCredentials(user, password or BROKER_PASSWORDS[user])
    return pika.BlockingConnection(
        pika.ConnectionParameters(
            host=AMQP_HOST,
            port=AMQP_PORT,
            credentials=credentials,
            heartbeat=0,
            connection_attempts=10,
            retry_delay=1,
        )
    )


class TestQueue:
    """An exclusive, server-named queue bound to EXCHANGE with ROUTING_KEY."""

    __test__ = False

    def __init__(
        self,
        channel: Any,
        exchange: str,
        routing_key: str,
        arguments: dict[str, Any] | None = None,
    ):
        self.channel = channel
        result = channel.queue_declare(queue="", exclusive=True, arguments=arguments)
        self.queue = result.method.queue
        channel.queue_bind(queue=self.queue, exchange=exchange, routing_key=routing_key)
        self.name = f"the test queue bound to {exchange} with routing key {routing_key}"

    def next(self, timeout: float) -> Message | None:
        """Takes the next message off the queue, acking it, or returns None when
        none arrives within TIMEOUT seconds."""
        deadline = time.monotonic() + timeout
        while True:
            message = self.take()
            if message is not None:
                return message
            remaining = deadline - time.monotonic()
            if remaining <= 0:
                return None
            time.sleep(min(0.1, remaining))

    def take(self) -> Message | None:
        """Takes one message off the queue at once, or returns None when it is
        empty."""
        method, properties, body = self.channel.basic_get(
            queue=self.queue, auto_ack=True
        )
        if method is None:
            return None
        return Message(method.exchange, method.routing_key, properties, body)


def publish(
    channel: Any,
    exchange: str,
    routing_key: str,
    body: str | bytes,
    message_id: str | None = None,
) -> None:
    """Publishes BODY as persistent JSON, and fails unless the broker routes it
    to at least one queue and confirms it. The channel must be in confirm
    mode."""
    channel.basic_publish(
        exchange=exchange,
        routing_key=routing_key,
        body=body,
        properties=pika.BasicProperties(
            content_type="application/json", delivery_mode=2, message_id=message_id
        ),
        mandatory=True,
    )


def channel(connection: pika.BlockingConnection) -> Any:
    """A channel on CONNECTION in confirm mode, so a publish that the broker
    does not route or confirm raises."""
    ch = connection.channel()
    ch.confirm_delivery()
    return ch


@dataclass(frozen=True)
class Reply:
    status: int
    text: str

    def json(self) -> Any:
        return json.loads(self.text)


def management(method: str, path: str, body: Any = None) -> Reply:
    """Calls the management API as dev."""
    session = requests.Session()
    session.trust_env = False
    r = session.request(
        method,
        MANAGEMENT_URL + path,
        auth=(DEV_USER, BROKER_PASSWORDS[DEV_USER]),
        json=body,
        timeout=10,
    )
    return Reply(r.status_code, r.text)


def quote(name: str) -> str:
    """NAME as one segment of a management API path."""
    return urllib.parse.quote(name, safe="")


def queue_stat(queue: str, field: str) -> str:
    """FIELD of QUEUE, such as messages_ready or consumers, as the broker itself
    counts it. The management API's counts lag behind the broker's."""
    out = docker.compose(
        "exec",
        "-T",
        "rabbitmq",
        "rabbitmqctl",
        "-q",
        "list_queues",
        "--no-table-headers",
        "name",
        field,
        check=True,
        merge=False,
    )
    rows = [line.split() for line in out.output.splitlines() if line.strip()]
    values = [row[1] for row in rows if row[0] == queue]
    if len(values) != 1:
        raise AssertionError(
            f"rabbitmqctl lists {len(values)} queues named {queue}: {out.output[:500]}"
        )
    return values[0]


def consumers_from(queue: str, peer_host: str) -> int:
    """How many consumers on QUEUE the broker lists for channels from
    PEER_HOST, an address on the run's network."""
    if not peer_host:
        raise AssertionError("no address to count the consumers from")
    reply = management("GET", "/consumers/%2F")
    if reply.status != 200:
        raise AssertionError(
            f"GET /consumers gave status {reply.status}: {reply.text[:300]}"
        )
    return sum(
        1
        for c in reply.json()
        if c["queue"]["name"] == queue
        and c["channel_details"]["peer_host"] == peer_host
    )


def connections_from(peer_host: str) -> list[str]:
    """The names of the broker's connections from PEER_HOST."""
    if not peer_host:
        raise AssertionError("no address to list the connections from")
    reply = management("GET", "/connections")
    if reply.status != 200:
        raise AssertionError(
            f"GET /connections gave status {reply.status}: {reply.text[:300]}"
        )
    return [c["name"] for c in reply.json() if c["peer_host"] == peer_host]


def close_connection(name: str) -> None:
    reply = management("DELETE", f"/connections/{quote(name)}")
    if reply.status != 204:
        raise AssertionError(
            f"closing the connection {name} gave status {reply.status}: {reply.text[:300]}"
        )
