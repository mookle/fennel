"""The Docker CLI and the Compose plugin, as the suite drives them.

compose() sends a command to the run's project, with the same files and
environment run.sh starts it with. Containers starts containers with
docker run, gives each the run's label, and removes them all at the end of
the scenario.
"""

import os
import subprocess
import uuid
from dataclasses import dataclass

from support import settings


@dataclass(frozen=True)
class Result:
    """The exit code, None when the command ran past its timeout, and the
    output. With merge, the output holds stdout and stderr together, and
    errors is empty; without it, errors holds stderr."""

    code: int | None
    output: str
    errors: str = ""


def run(
    args: list[str],
    timeout: float = 120,
    check: bool = False,
    env: dict[str, str] | None = None,
    cwd: str | None = None,
    merge: bool = True,
) -> Result:
    """Runs ARGS and returns its exit code and its output. With CHECK it fails
    on any code but 0."""
    try:
        p = subprocess.run(
            args,
            check=False,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT if merge else subprocess.PIPE,
            text=True,
            errors="replace",
            timeout=timeout,
            env=env,
            cwd=cwd,
        )
    except subprocess.TimeoutExpired as e:
        out = (
            e.stdout.decode(errors="replace")
            if isinstance(e.stdout, bytes)
            else (e.stdout or "")
        )
        result = Result(None, out)
    else:
        result = Result(p.returncode, p.stdout, p.stderr or "")
    if check and result.code != 0:
        raise AssertionError(
            f"{' '.join(args)} exited {result.code}: {(result.output + result.errors)[-1000:]}"
        )
    return result


def compose_args() -> list[str]:
    repo = settings.repo_dir()
    return [
        "docker",
        "compose",
        "-p",
        settings.run_project(),
        "--project-directory",
        repo,
        "-f",
        f"{repo}/compose.yaml",
        "-f",
        f"{repo}/tests/system/compose.yaml",
    ]


def compose(
    *args: str, timeout: float = 180, check: bool = False, merge: bool = True
) -> Result:
    """Runs docker compose ARGS on the run's project."""
    return run(compose_args() + list(args), timeout=timeout, check=check, merge=merge)


def container_of(service: str) -> str:
    """The id of the one running container of SERVICE in the run's project."""
    out = compose("ps", "-q", service, check=True, merge=False).output.split()
    if len(out) != 1:
        raise AssertionError(
            f"the run's project has {len(out)} containers of {service}, want 1: {out}"
        )
    return out[0]


def inspect(container: str, template: str) -> str:
    return run(
        ["docker", "inspect", "-f", template, container], check=True
    ).output.strip()


def ip_on_network(container: str) -> str:
    """The address of CONTAINER on the run's network."""
    network = settings.run_network()
    ip = inspect(
        container, f'{{{{(index .NetworkSettings.Networks "{network}").IPAddress}}}}'
    )
    if not ip:
        raise AssertionError(f"{container} has no address on {network}")
    return ip


def health(container: str) -> str:
    """The health status of CONTAINER, or an empty string when it has no
    healthcheck."""
    return inspect(container, "{{if .State.Health}}{{.State.Health.Status}}{{end}}")


def logs(container: str) -> str:
    return run(["docker", "logs", container], check=True).output


def compose_logs(service: str) -> str:
    return compose("logs", "--no-log-prefix", service, check=True).output


def restore(service: str) -> None:
    """Brings SERVICE of the run's project back up, and fails unless it runs,
    and is healthy where it has a healthcheck."""
    compose("up", "-d", "--wait", "--no-build", service, check=True)
    container = container_of(service)
    state = inspect(container, "{{.State.Status}}")
    status = health(container)
    if state != "running" or status not in ("", "healthy"):
        raise AssertionError(
            f"{service} is {state}, health '{status}', after it was restored"
        )


def env_args(env: dict[str, str | None]) -> list[str]:
    """docker run -e arguments for ENV. A variable whose value is None is left
    unset."""
    args = []
    for name, value in env.items():
        if value is not None:
            args += ["-e", f"{name}={value}"]
    return args


def without(names: list[str]) -> dict[str, str]:
    """This process's environment without the variables NAMES."""
    return {k: v for k, v in os.environ.items() if k not in names}


class Containers:
    """The containers one scenario starts with docker run."""

    def __init__(self) -> None:
        self.names: list[str] = []

    def name(self, hint: str) -> str:
        # Short, since another container reaches it by this name, and a DNS
        # label holds 63 characters at most. The run's label, not the name,
        # ties it to the run.
        name = f"{hint}-{uuid.uuid4().hex[:12]}"
        self.names.append(name)
        return name

    def start(
        self,
        image: str,
        hint: str,
        env: dict[str, str | None],
        network: str | None = None,
        extra: list[str] | None = None,
    ) -> str:
        """Starts IMAGE detached, and returns the container's name."""
        name = self.name(hint)
        args = [
            "docker",
            "run",
            "-d",
            "--name",
            name,
            "--label",
            f"{settings.RUN_LABEL}={settings.run_project()}",
        ]
        if network:
            args += ["--network", network]
        args += env_args(env) + (extra or []) + [image]
        run(args, check=True)
        return name

    def run_to_exit(
        self,
        image: str,
        hint: str,
        env: dict[str, str | None],
        timeout: float,
        network: str | None = None,
    ) -> Result:
        """Runs IMAGE in the foreground until it exits, or for TIMEOUT seconds,
        and returns its code, None on the timeout, and its output."""
        name = self.name(hint)
        args = [
            "docker",
            "run",
            "--rm",
            "--name",
            name,
            "--label",
            f"{settings.RUN_LABEL}={settings.run_project()}",
        ]
        if network:
            args += ["--network", network]
        result = run(args + env_args(env) + [image], timeout=timeout)
        run(["docker", "rm", "-f", "-v", name])
        return result

    def remove_all(self) -> None:
        for name in self.names:
            run(["docker", "rm", "-f", "-v", name])
        self.names = []


def url_password(url: str) -> str:
    """The password in URL, of the form scheme://user:password@host."""
    userinfo = url.split("://", 1)[1].split("@", 1)[0]
    (_, password) = userinfo.split(":", 1)
    return password
