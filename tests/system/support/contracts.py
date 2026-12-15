"""The contracts, read from the repository that the runner mounts read-only:
the examples in contracts/product.openapi.yaml, and the example message of
each event in contracts/events.md."""

import json
import os
from typing import Any

import yaml

from support import settings


def openapi_example(contract: str, name: str) -> Any:
    """The value of the example NAME in contracts/CONTRACT."""
    with open(os.path.join(settings.repo_dir(), "contracts", contract)) as f:
        return yaml.safe_load(f)["components"]["examples"][name]["value"]


def event_example(event: str) -> dict[str, Any]:
    """The example message of EVENT in contracts/events.md, parsed."""
    with open(os.path.join(settings.repo_dir(), "contracts", "events.md")) as f:
        return example_in(f.read(), event)


EXAMPLE_HEADING = "#### Example"


def example_in(text: str, event: str) -> dict[str, Any]:
    """The first json block under the heading #### Example in the section
    ### `EVENT` of TEXT, parsed. It fails when the section, the heading or the
    block is missing."""
    lines = text.split("\n")
    section = f"### `{event}`"
    if section not in lines:
        raise AssertionError(f"events.md has no section {section}")
    rest = lines[lines.index(section) + 1 :]
    ends = [i for i, line in enumerate(rest) if line.startswith("### ")]
    rest = rest[: ends[0]] if ends else rest
    if EXAMPLE_HEADING not in rest:
        raise AssertionError(f"the section {section} has no heading {EXAMPLE_HEADING}")
    rest = rest[rest.index(EXAMPLE_HEADING) + 1 :]
    if "```json" not in rest:
        raise AssertionError(f"the example of {event} has no json block")
    rest = rest[rest.index("```json") + 1 :]
    if "```" not in rest:
        raise AssertionError(f"the example of {event} has no end to its json block")
    return json.loads("\n".join(rest[: rest.index("```")]))
