"""Waiting for messages on a queue.

A source is anything with a name and a next(timeout) method that returns the
next message, or None when none arrives within TIMEOUT seconds. A test queue
on the broker is one (support/broker.py); the support layer's tests use a
fake. The functions here hold the rules: a wait fails naming the queue and the
timeout, and a step that asserts exactly N matching messages keeps reading
for the settle window after the Nth, and fails on one more.
"""

import time
from collections.abc import Callable
from typing import Protocol, TypeVar

from support.settings import EVENT_TIMEOUT, SETTLE_WINDOW

M = TypeVar("M")


class Source(Protocol[M]):
    name: str

    def next(self, timeout: float) -> M | None: ...


def wait_for(
    source: Source[M],
    match: Callable[[M], bool],
    what: str,
    timeout: float = EVENT_TIMEOUT,
) -> M:
    """Reads SOURCE until a message matches, and returns it. It fails, naming
    the queue and the timeout, when none matches within TIMEOUT seconds."""
    (found,) = expect_exactly(source, match, 1, what, timeout=timeout, settle=0.0)
    return found


def expect_one(
    source: Source[M],
    match: Callable[[M], bool],
    what: str,
    timeout: float = EVENT_TIMEOUT,
    settle: float = SETTLE_WINDOW,
) -> M:
    """Reads SOURCE until a message matches, then for SETTLE seconds more, and
    returns the match. It fails when none matches within TIMEOUT seconds, or
    when a second match arrives within the settle window."""
    (found,) = expect_exactly(source, match, 1, what, timeout=timeout, settle=settle)
    return found


def expect_exactly(
    source: Source[M],
    match: Callable[[M], bool],
    count: int,
    what: str,
    timeout: float = EVENT_TIMEOUT,
    settle: float = SETTLE_WINDOW,
) -> list[M]:
    """Reads SOURCE until COUNT messages match, then for SETTLE seconds more,
    and returns the matches. It fails when fewer than COUNT match within
    TIMEOUT seconds, or when another match arrives within the settle window.
    Messages that do not match are read and dropped."""
    matches: list[M] = []
    others = 0
    deadline = time.monotonic() + timeout
    while len(matches) < count:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            raise AssertionError(
                f"{len(matches)} of {count} {what} reached {source.name} within "
                f"{timeout:g} seconds; it received {others} other messages"
            )
        message = source.next(remaining)
        if message is None:
            continue
        if match(message):
            matches.append(message)
        else:
            others += 1
    settle_until = time.monotonic() + settle
    while (remaining := settle_until - time.monotonic()) > 0:
        message = source.next(remaining)
        if message is not None and match(message):
            raise AssertionError(
                f"another {what} reached {source.name} within the settle window of "
                f"{settle:g} seconds, after the {count} expected"
            )
    return matches


def expect_none_before(
    source: Source[M],
    match: Callable[[M], bool],
    control: Callable[[M], bool],
    what: str,
    control_what: str,
    timeout: float = EVENT_TIMEOUT,
) -> M:
    """Reads SOURCE until the control message arrives, and fails if a message
    that matches arrives before it. The control is a message that reaches the
    queue after any matching one would, so its arrival shows the queue would
    have held a match. It fails, naming the queue and the timeout, when the
    control does not arrive within TIMEOUT seconds."""

    def either(message: M) -> bool:
        if match(message):
            raise AssertionError(f"{what} reached {source.name}, before {control_what}")
        return control(message)

    return wait_for(source, either, control_what, timeout=timeout)


def poll(
    probe: Callable[[], M],
    done: Callable[[M], bool],
    timeout: float,
    interval: float = 1.0,
) -> M:
    """Calls PROBE until DONE holds for its result, or TIMEOUT seconds pass,
    and returns the last result. The caller asserts on it."""
    deadline = time.monotonic() + timeout
    while True:
        result = probe()
        if done(result) or time.monotonic() >= deadline:
            return result
        time.sleep(interval)


def hold(
    probe: Callable[[], M],
    done: Callable[[M], bool],
    what: str,
    timeout: float = EVENT_TIMEOUT,
    window: float = SETTLE_WINDOW,
    interval: float = 0.5,
) -> M:
    """Calls PROBE until DONE has held for every result throughout WINDOW
    seconds, and returns the last result. A result for which DONE does not
    hold starts the window again. It fails, naming WHAT and the last result,
    when no window has begun by TIMEOUT seconds."""
    deadline = time.monotonic() + timeout
    since: float | None = None
    while True:
        result = probe()
        now = time.monotonic()
        if not done(result):
            since = None
        elif since is None:
            since = now
        if since is not None and now - since >= window:
            return result
        if since is None and now >= deadline:
            raise AssertionError(
                f"{what} did not hold for {window:g} seconds within {timeout:g} "
                f"seconds; the last read gave {result!r}"
            )
        time.sleep(interval)


class StartingWith:
    """A source that gives FIRST, a message already taken off SOURCE, and then
    reads SOURCE, so a wait counts a message a step took at once."""

    def __init__(self, first: M, source: Source[M]):
        self.name = source.name
        self.pending: list[M] = [first]
        self.source = source

    def next(self, timeout: float) -> M | None:
        if self.pending:
            return self.pending.pop()
        return self.source.next(timeout)
