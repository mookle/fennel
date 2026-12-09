"""Tests of reading dependencies from a resolved config, in support/config.py."""

import pytest

from support.config import dependency_control, depends_on

CONFIG = {
    "services": {
        "order": {"depends_on": {"order-db": {"condition": "service_healthy"}}},
        "order-db": {},
        "cart": {},
    }
}


def test_depends_on_reads_the_dependencies():
    assert depends_on(CONFIG, "order") == {"order-db"}


def test_depends_on_reads_a_missing_key_as_no_dependency():
    assert depends_on(CONFIG, "cart") == set()


def test_dependency_control_passes_when_the_probe_sees_the_control():
    dependency_control(CONFIG)


def test_dependency_control_fails_when_the_probe_misses_the_control():
    config = {"services": {"order": {}, "order-db": {}}}
    with pytest.raises(AssertionError, match="lacks the control order-db"):
        dependency_control(config)
