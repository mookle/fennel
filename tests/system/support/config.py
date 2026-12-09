"""The resolved Compose configuration, and the contracts, read from the
repository that the runner mounts read-only."""

import json
import os
import shutil
import tempfile
from typing import Any

import yaml

from support import docker, settings

PORT_VARIABLES = [var for var, _, _ in settings.PUBLISHED_PORTS.values()]


def tree_config() -> dict[str, Any]:
    """The resolved config of the tree's project: compose.yaml in the
    repository, with its .env."""
    result = docker.run(
        [
            "docker",
            "compose",
            "--project-directory",
            settings.repo_dir(),
            "config",
            "--format",
            "json",
        ],
        env=docker.without(PORT_VARIABLES + ["COMPOSE_PROJECT_NAME", "COMPOSE_FILE"]),
        check=True,
        merge=False,
    )
    return json.loads(result.output)


def run_config() -> dict[str, Any]:
    """The resolved config of the run's project."""
    return json.loads(
        docker.compose("config", "--format", "json", check=True, merge=False).output
    )


def config_in(folder: str, ports: dict[str, str] | None = None) -> dict[str, Any]:
    """The resolved config of a copy of compose.yaml in a folder named FOLDER.
    The copy has no .env, and only the port variables in PORTS are set."""
    with tempfile.TemporaryDirectory() as tmp:
        where = os.path.join(tmp, folder)
        os.mkdir(where)
        shutil.copy(os.path.join(settings.repo_dir(), "compose.yaml"), where)
        env = docker.without(PORT_VARIABLES + ["COMPOSE_PROJECT_NAME", "COMPOSE_FILE"])
        env.update(ports or {})
        # Compose finds compose.yaml in the working directory, and names the
        # project after that folder.
        result = docker.run(
            ["docker", "compose", "config", "--format", "json"],
            env=env,
            cwd=where,
            check=True,
            merge=False,
        )
        return json.loads(result.output)


def service(config: dict[str, Any], name: str) -> dict[str, Any]:
    return config["services"][name]


def environment(config: dict[str, Any], name: str, variable: str) -> str:
    value = service(config, name)["environment"][variable]
    if not isinstance(value, str):
        raise TypeError(f"{name}'s {variable} is {value!r}, not a string")
    return value


def depends_on(config: dict[str, Any], name: str) -> set[str]:
    """The services NAME depends on. The resolved config leaves out the
    depends_on key of a service that depends on nothing, so a missing key
    reads as no dependency. A step that asserts a dependency is absent calls
    dependency_control first, so a config this probe cannot read fails."""
    svc = service(config, name)
    return set(svc["depends_on"]) if "depends_on" in svc else set()


# A dependency compose.yaml declares, which the probe must see before any
# step trusts it to report that a dependency is absent.
CONTROL_DEPENDENCY = ("order", "order-db")


def dependency_control(config: dict[str, Any]) -> None:
    """Fail unless depends_on sees the control dependency in CONFIG."""
    name, dependency = CONTROL_DEPENDENCY
    deps = depends_on(config, name)
    if dependency not in deps:
        raise AssertionError(
            f"the probe reads {name}'s dependencies as {sorted(deps)}, "
            f"which lacks the control {dependency}"
        )


def healthcheck_command(config: dict[str, Any], name: str) -> list[str]:
    """The CMD healthcheck of NAME, as Compose runs it. The resolved config
    keeps the $$ escape, which Compose turns into $ when it runs the check."""
    test = service(config, name)["healthcheck"]["test"]
    if test[0] != "CMD":
        raise AssertionError(f"{name}'s healthcheck is {test!r}, not a CMD")
    return [arg.replace("$$", "$") for arg in test[1:]]


def contract(name: str) -> dict[str, Any]:
    """contracts/NAME, parsed."""
    with open(os.path.join(settings.repo_dir(), "contracts", name)) as f:
        return yaml.safe_load(f)


def example(contract_name: str, example_name: str) -> Any:
    return contract(contract_name)["components"]["examples"][example_name]["value"]


def repo_text(path: str) -> str:
    with open(os.path.join(settings.repo_dir(), path)) as f:
        return f.read()
