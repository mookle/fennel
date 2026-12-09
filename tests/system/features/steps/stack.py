"""Steps about the stack as Compose runs it: the resolved config, published
ports, health, users, the containers a scenario starts, and the start-up
checks of each image."""

import json
import os
import re

from behave import given, then, when

from support import checks, config, docker, settings
from support.watch import poll

# What each refusal scenario sets beside the variable it leaves out: every
# other variable the image needs, as the old checks set them. A URL at
# 127.0.0.1:1, inside a container, names a port at which nothing listens.
REFUSAL_ENV = {
    ("cart", "FENNEL_CART_PRODUCT_TOKEN"): {
        "FENNEL_CART_PRODUCT_URL": settings.PRODUCT_URL_FOR_CART
    },
    ("cart", "FENNEL_CART_PRODUCT_URL"): {
        "FENNEL_CART_PRODUCT_TOKEN": "acceptance-token"
    },
    ("cart", "FENNEL_CART_AMQP_URL"): {
        "FENNEL_CART_PRODUCT_URL": settings.PRODUCT_URL_FOR_CART,
        "FENNEL_CART_PRODUCT_TOKEN": "acceptance-token",
    },
    ("order", "FENNEL_ORDER_DSN"): {
        "FENNEL_ORDER_AMQP_URL": f"amqp://order:{settings.BROKER_PASSWORDS['order']}@127.0.0.1:1",
    },
    ("order", "FENNEL_ORDER_AMQP_URL"): {"FENNEL_ORDER_DSN": settings.ORDER_DSN},
    ("product", "FENNEL_PRODUCT_AMQP_URL"): {
        "FENNEL_PRODUCT_DSN": settings.PRODUCT_DSN,
        "FENNEL_PRODUCT_TOKEN_ACCEPTANCE": "acceptance-011-token",
    },
}
VALUES = {
    "unset": None,
    "empty": "",
    "one space": " ",
    "several spaces": "   ",
    "a tab": "\t",
}


@when(
    "the {service} image runs for up to {seconds:d} seconds with {variable} {state}, and the other variables it needs set"
)
def image_runs(context, service, seconds, variable, state):
    env = dict(REFUSAL_ENV[(service, variable)])
    env[variable] = VALUES[state]
    # order's checks ran it on the stack's network, where its database is.
    network = (
        settings.run_network()
        if service == "order" and variable == "FENNEL_ORDER_AMQP_URL"
        else None
    )
    context.run_result = context.containers.run_to_exit(
        settings.image(service), f"{service}-refuse", env, seconds, network=network
    )
    context.run_seconds = seconds


@then("it exited non-zero, and its output names {text}")
def exited_naming(context, text):
    exited_saying(context, text)


@then('it exited non-zero, and its output says "{text}"')
def exited_saying(context, text):
    result = context.run_result
    if result.code is None:
        raise AssertionError(
            f"the image did not exit within {context.run_seconds} seconds"
        )
    # 125 to 127 are docker run's own failures to run the image.
    if result.code in (0, 125, 126, 127):
        raise AssertionError(f"the image exited {result.code}: {result.output[-500:]}")
    if text not in result.output:
        raise AssertionError(
            f"the output does not hold {text!r}: {result.output[-1000:]}"
        )


@given('the container logs "{text}" within {seconds:d} seconds')
@then('the container logs "{text}" within {seconds:d} seconds')
def container_logs(context, text, seconds):
    log = poll(lambda: docker.logs(context.container), lambda out: text in out, seconds)
    if text not in log:
        raise AssertionError(
            f"the container's log holds no {text!r} after {seconds} seconds: {log[-1000:]}"
        )


@then("the container has not restarted")
def not_restarted(context):
    state = docker.inspect(
        context.container, "{{.State.StartedAt}} {{.RestartCount}} {{.State.Running}}"
    )
    want = f"{context.container_started} 0 true"
    if state != want:
        raise AssertionError(f"the container's state is {state!r}, want {want!r}")


@then("the {service} service runs as a user other than root")
def not_root(context, service):
    result = docker.compose("exec", "-T", service, "id", "-u", check=True, merge=False)
    uid = result.output.strip()
    if not re.fullmatch(r"[0-9]+", uid) or uid == "0":
        raise AssertionError(
            f"id -u in {service} prints {uid!r}, want a user id other than 0"
        )


@then("{service} reports healthy")
def reports_healthy(context, service):
    status = docker.health(docker.container_of(service))
    if status != "healthy":
        raise AssertionError(f"{service} reports {status!r}, want healthy")


@then("the configuration gives {service} no dependency on another service")
def no_dependency(context, service):
    tree = config.tree_config()
    config.dependency_control(tree)
    deps = config.depends_on(tree, service)
    if deps:
        raise AssertionError(f"{service} depends on {sorted(deps)}")


@then(
    "the configuration makes {service} depend on {dependency} only, and {dependency2} on nothing"
)
def depends_only(context, service, dependency, dependency2):
    tree = config.tree_config()
    got = (config.depends_on(tree, service), config.depends_on(tree, dependency2))
    if got != ({dependency}, set()):
        raise AssertionError(
            f"{service} depends on {sorted(got[0])}, and {dependency2} on {sorted(got[1])}"
        )


def published(service: str) -> str:
    """Where the run's project publishes the container port of SERVICE."""
    _, _, target = settings.PUBLISHED_PORTS[service]
    return docker.compose(
        "port", service, str(target), check=True, merge=False
    ).output.strip()


@then("the stack publishes {service}'s container port on loopback")
def publishes_on_loopback(context, service):
    address = published(service)
    if not re.fullmatch(r"127\.0\.0\.1:[0-9]+", address):
        raise AssertionError(
            f"docker compose port prints {address!r} for {service}, want 127.0.0.1:<port>"
        )


@then(
    "with no port variable set, {service} publishes its container port only, on loopback at its default host port"
)
def default_port(context, service):
    _, default, target = settings.PUBLISHED_PORTS[service]
    ports = config.service(config.config_in("defaults"), service)["ports"]
    got = [(p["target"], p["host_ip"], p["published"]) for p in ports]
    want = [(target, "127.0.0.1", default)]
    if got != want:
        raise AssertionError(f"{service} publishes {got}, want {want}")


@then("with no port variable set, no service publishes the AMQP port")
def no_amqp_port(context):
    services = config.config_in("defaults")["services"]
    # The control: the same probe sees the port rabbitmq does publish.
    if [p["target"] for p in services["rabbitmq"]["ports"]] != [
        settings.PUBLISHED_PORTS["rabbitmq"][2]
    ]:
        raise AssertionError(
            f"rabbitmq publishes {services['rabbitmq']['ports']}, so the probe proves nothing"
        )
    for name, svc in services.items():
        if "ports" not in svc:
            continue
        for p in svc["ports"]:
            if p["published"] == str(settings.AMQP_CONTAINER_PORT) or (
                name == "rabbitmq" and p["target"] == settings.AMQP_CONTAINER_PORT
            ):
                raise AssertionError(f"{name} publishes {p}")


@then("the container's log does not hold its AMQP password")
def container_log_clean(context):
    checks.absent(
        context.amqp_password,
        docker.logs(context.container),
        "the container's log",
        control="the broker",
    )


# Each checkout's own project (task 013).


@then("compose.yaml sets no top-level name")
def no_top_level_name(context):
    text = config.repo_text("compose.yaml")
    # The control: the same search finds the top-level services key.
    if not re.search(r"^services:", text, re.MULTILINE):
        raise AssertionError(
            "compose.yaml has no top-level services key, so the search proves nothing"
        )
    if re.search(r"^name:", text, re.MULTILINE):
        raise AssertionError("compose.yaml has a top-level name")


@then("a copy of compose.yaml in a folder named {folder} makes a project named {name}")
def copy_names_project(context, folder, name):
    got = config.config_in(folder)["name"]
    if got != name:
        raise AssertionError(
            f"in a folder named {folder}, the project is {got!r}, want {name!r}"
        )


@then("the tree's project takes the name of the tree's folder")
def tree_named_after_folder(context):
    folder = os.path.basename(settings.repo_dir())
    got = config.tree_config()["name"]
    if got != folder:
        raise AssertionError(
            f"the tree's folder is {folder}, and its project is {got!r}"
        )


def check_ports(resolved: dict, published) -> None:
    """Every port in RESOLVED is on loopback, and each service publishes
    exactly its container port. PUBLISHED, given a service and its line in
    PUBLISHED_PORTS, gives the host port the config must name, or ANY."""
    services = resolved["services"]
    problems = []
    got = {}
    for name, svc in services.items():
        if "ports" not in svc:
            continue
        got[name] = [p["target"] for p in svc["ports"]]
        for p in svc["ports"]:
            if p["host_ip"] != "127.0.0.1":
                problems.append(
                    f"{name} publishes {p['target']} on host IP {p['host_ip']!r}"
                )
    want = {name: [target] for name, (_, _, target) in settings.PUBLISHED_PORTS.items()}
    if got != want:
        problems.append(f"the published container ports are {got}, want {want}")
    for i, (name, (var, default, target)) in enumerate(
        settings.PUBLISHED_PORTS.items()
    ):
        want_published = published(i, default)
        if want_published is ANY or name not in services:
            continue
        for p in services[name]["ports"]:
            # An empty port variable leaves the field out of the config.
            got_published = {k: v for k, v in p.items() if k == "published"}
            if got_published != (
                {} if want_published is None else {"published": want_published}
            ):
                problems.append(
                    f"{name} publishes {target} on host port {got_published!r}, want {want_published!r}"
                )
    if problems:
        raise AssertionError("; ".join(problems))


ANY = object()
PORT_OFFSET = 20001


@then(
    "with every port variable unset, each service publishes its container port on loopback at its default host port"
)
def ports_default(context):
    check_ports(config.config_in("defaults"), lambda i, default: default)


@then(
    "with each port variable set to a number of its own, its service publishes its container port on loopback at that number"
)
def ports_set(context):
    ports = {
        var: str(PORT_OFFSET + i)
        for i, (var, _, _) in enumerate(settings.PUBLISHED_PORTS.values())
    }
    check_ports(config.config_in("set", ports), lambda i, default: str(PORT_OFFSET + i))


@then(
    "with every port variable empty, each service publishes its container port on loopback, at a host port Docker picks"
)
def ports_empty(context):
    ports = {var: "" for var, _, _ in settings.PUBLISHED_PORTS.values()}
    check_ports(config.config_in("empty", ports), lambda i, default: None)


@then("the stack publishes the container port of every service on loopback")
def compose_port_each(context):
    for service in settings.PUBLISHED_PORTS:
        publishes_on_loopback(context, service)


@then(
    "every service in the run's configuration publishes its container port on loopback, and no other port"
)
def run_config_ports(context):
    check_ports(config.run_config(), lambda i, default: ANY)


@then(
    "every container of the stack publishes its container port on loopback, and no other port"
)
def running_ports(context):
    for service, (_, _, target) in settings.PUBLISHED_PORTS.items():
        container = docker.container_of(service)
        ports = json.loads(docker.inspect(container, "{{json .NetworkSettings.Ports}}"))
        bound = {key: bindings for key, bindings in ports.items() if bindings}
        if sorted(bound) != [f"{target}/tcp"]:
            raise AssertionError(
                f"{service} publishes {sorted(bound)}, want only {target}/tcp"
            )
        for binding in bound[f"{target}/tcp"]:
            if binding["HostIp"] != "127.0.0.1":
                raise AssertionError(
                    f"{service} publishes {target} on {binding['HostIp']}"
                )
