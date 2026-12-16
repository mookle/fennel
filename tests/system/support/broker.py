"""The broker, as the suite sees it: over AMQP as dev, and through the
management API.

A scenario observes events through test queues of its own. A test queue is
exclusive and server-named, declared as dev over the scenario's AMQP
connection and bound to the exchange it watches, so the broker deletes it
when the connection closes at the end of the scenario. A dead-letter queue
has no consumer, so a scenario reads it directly.
"""

import json
import time
import urllib.parse
from dataclasses import dataclass
from typing import Any

import pika
import requests

from support.payload import decode_json
from support.settings import (
    AMQP_HOST,
    AMQP_PORT,
    BROKER_PASSWORDS,
    DEV_USER,
    MANAGEMENT_URL,
)


@dataclass(frozen=True)
class Message:
    """A message as a queue gave it."""

    exchange: str
    routing_key: str
    properties: pika.BasicProperties
    body: bytes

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


def connect() -> pika.BlockingConnection:
    """Opens an AMQP connection to the run's broker as dev. Heartbeats are off,
    so the connection survives a step that keeps the suite away from it for a
    while."""
    credentials = pika.PlainCredentials(DEV_USER, BROKER_PASSWORDS[DEV_USER])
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


class _Reader:
    """Reads the queue QUEUE one message at a time, with basic.get."""

    queue: str
    name: str
    auto_ack: bool

    def __init__(self, channel: Any):
        self.channel = channel

    def next(self, timeout: float) -> Message | None:
        """Takes the next message off the queue, or returns None when none
        arrives within TIMEOUT seconds."""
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
            queue=self.queue, auto_ack=self.auto_ack
        )
        if method is None:
            return None
        return Message(method.exchange, method.routing_key, properties, body)


class TestQueue(_Reader):
    """An exclusive, server-named queue bound to EXCHANGE with ROUTING_KEY. It
    acks each message it takes."""

    __test__ = False
    auto_ack = True

    def __init__(
        self,
        channel: Any,
        exchange: str,
        routing_key: str,
        arguments: dict[str, Any] | None = None,
    ):
        super().__init__(channel)
        result = channel.queue_declare(queue="", exclusive=True, arguments=arguments)
        self.queue = result.method.queue
        channel.queue_bind(queue=self.queue, exchange=exchange, routing_key=routing_key)
        self.name = f"the test queue bound to {exchange} with routing key {routing_key}"


class DeadLetterQueue(_Reader):
    """The dead-letter queue of the service queue SERVICE_QUEUE. It acks
    nothing, so every message it takes goes back to the queue when the
    scenario's connection closes, and the queue keeps what other scenarios
    left there."""

    auto_ack = False

    def __init__(self, channel: Any, service_queue: str):
        super().__init__(channel)
        self.queue = f"{service_queue}.dead-letter"
        self.name = self.queue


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


def management(method: str, path: str) -> Reply:
    """Calls the management API as dev."""
    session = requests.Session()
    session.trust_env = False
    r = session.request(
        method,
        MANAGEMENT_URL + path,
        auth=(DEV_USER, BROKER_PASSWORDS[DEV_USER]),
        timeout=10,
    )
    return Reply(r.status_code, r.text)


def quote(name: str) -> str:
    """NAME as one segment of a management API path."""
    return urllib.parse.quote(name, safe="")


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


@dataclass(frozen=True)
class QueueCounts:
    """What the management API counts on a queue."""

    messages_ready: int
    messages_unacknowledged: int


def queue_counts(queue: str) -> QueueCounts:
    """The ready and the unacknowledged messages the broker counts on QUEUE."""
    reply = management("GET", f"/queues/%2F/{quote(queue)}")
    if reply.status != 200:
        raise AssertionError(
            f"GET /queues/%2F/{queue} gave status {reply.status}: {reply.text[:300]}"
        )
    return decode_json(QueueCounts, reply.text)
