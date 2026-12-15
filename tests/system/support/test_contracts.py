"""Tests of reading an event's example message, in support/contracts.py."""

import pytest

from support.contracts import example_in

TEXT = """# Events

### `first.event`

#### `data` schema

```json
{"type": "object"}
```

#### Example

```json
{"type": "first.event", "data": {"n": 1}}
```

### `second.event`

#### `data` schema

```json
{"type": "object"}
```
"""


def test_example_in_reads_the_block_under_the_example_heading():
    assert example_in(TEXT, "first.event") == {
        "type": "first.event",
        "data": {"n": 1},
    }


def test_example_in_does_not_read_past_its_own_section():
    with pytest.raises(AssertionError, match="has no heading #### Example"):
        example_in(TEXT, "second.event")


def test_example_in_fails_naming_a_missing_section():
    with pytest.raises(AssertionError, match="no section ### `third.event`"):
        example_in(TEXT, "third.event")
