"""Tests of the waits in support/watch.py, against a fake queue."""

import time

import pytest

from support.watch import (
    StartingWith,
    expect_exactly,
    expect_none_before,
    expect_one,
    wait_for,
)


class FakeQueue:
    """A queue that delivers each message once its time, in seconds after the
    queue is made, has come."""

    def __init__(self, name: str, schedule: list[tuple[float, str]]):
        self.name = name
        self.start = time.monotonic()
        self.schedule = sorted(schedule)

    def next(self, timeout: float) -> str | None:
        deadline = time.monotonic() + timeout
        if self.schedule:
            at, message = self.schedule[0]
            due = self.start + at
            if due <= deadline:
                time.sleep(max(0.0, due - time.monotonic()))
                self.schedule.pop(0)
                return message
        time.sleep(max(0.0, deadline - time.monotonic()))
        return None


def is_a(message: str) -> bool:
    return message.startswith("a")


def test_expect_one_returns_the_match_when_no_second_arrives():
    q = FakeQueue("q", [(0.05, "b1"), (0.1, "a1"), (0.2, "b2")])
    assert expect_one(q, is_a, "an a", timeout=1, settle=0.3) == "a1"


def test_expect_one_fails_when_a_second_match_arrives_within_the_settle_window():
    q = FakeQueue("the test queue", [(0.05, "a1"), (0.2, "a2")])
    with pytest.raises(
        AssertionError,
        match="another an a reached the test queue within the settle window",
    ):
        expect_one(q, is_a, "an a", timeout=1, settle=0.5)


def test_expect_one_passes_when_the_second_match_comes_after_the_settle_window():
    q = FakeQueue("q", [(0.05, "a1"), (0.6, "a2")])
    assert expect_one(q, is_a, "an a", timeout=1, settle=0.2) == "a1"


def test_expect_exactly_fails_on_one_more_than_the_count():
    q = FakeQueue("q", [(0.05, "a1"), (0.1, "a2"), (0.15, "a3")])
    with pytest.raises(AssertionError, match="after the 2 expected"):
        expect_exactly(q, is_a, 2, "an a", timeout=1, settle=0.3)


def test_wait_for_fails_naming_the_queue_and_the_timeout():
    q = FakeQueue("the test queue bound to fennel.events", [(0.05, "b1")])
    with pytest.raises(AssertionError) as e:
        wait_for(q, is_a, "an a", timeout=0.3)
    assert "the test queue bound to fennel.events" in str(e.value)
    assert "within 0.3 seconds" in str(e.value)


def test_expect_exactly_fails_naming_the_queue_and_the_timeout_when_too_few_arrive():
    q = FakeQueue("queue-x", [(0.05, "a1")])
    with pytest.raises(
        AssertionError, match="1 of 2 an a reached queue-x within 0.3 seconds"
    ):
        expect_exactly(q, is_a, 2, "an a", timeout=0.3, settle=0)


def test_expect_none_before_fails_when_a_match_precedes_the_control():
    q = FakeQueue("q", [(0.05, "a1"), (0.1, "control")])
    with pytest.raises(AssertionError, match="an a reached q, before the control"):
        expect_none_before(
            q, is_a, lambda m: m == "control", "an a", "the control", timeout=1
        )


def test_expect_none_before_fails_when_the_control_does_not_arrive():
    q = FakeQueue("q", [(0.05, "b1")])
    with pytest.raises(
        AssertionError, match="the control reached q within 0.3 seconds"
    ):
        expect_none_before(
            q, is_a, lambda m: m == "control", "an a", "the control", timeout=0.3
        )


def test_expect_none_before_returns_the_control():
    q = FakeQueue("q", [(0.05, "b1"), (0.1, "control")])
    assert (
        expect_none_before(
            q, is_a, lambda m: m == "control", "an a", "the control", timeout=1
        )
        == "control"
    )


def test_starting_with_counts_the_first_message_and_then_reads_the_source():
    q = FakeQueue("q", [(0.05, "a2")])
    with pytest.raises(AssertionError, match="after the 1 expected"):
        expect_one(StartingWith("a1", q), is_a, "an a", timeout=1, settle=0.3)


def test_starting_with_gives_the_first_message_when_the_source_holds_none():
    q = FakeQueue("q", [])
    assert (
        expect_one(StartingWith("a1", q), is_a, "an a", timeout=1, settle=0.1) == "a1"
    )
