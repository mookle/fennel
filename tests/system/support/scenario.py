"""What one scenario holds: its AMQP channel, the containers it starts, and
the services it stops or reconfigures. Each comes back when the scenario
ends, whether it passed or failed, through behave's cleanups."""

from support import broker, docker


def begin(context) -> None:
    """Called before each scenario."""
    context.containers = docker.Containers()
    context.add_cleanup(context.containers.remove_all)
    context.replies = {}
    context.queues = {}
    context.amqp = None


def amqp(context):
    """The scenario's AMQP channel as dev, in confirm mode. The connection
    closes when the scenario ends, and with it every test queue the scenario
    declared."""
    if context.amqp is None:
        connection = broker.connect()
        context.add_cleanup(_close, connection)
        context.amqp = broker.channel(connection)
    return context.amqp


def touch(context, service: str) -> None:
    """Records that the scenario stops, restarts or reconfigures SERVICE of the
    run's project, so the service is running and healthy again when the
    scenario ends."""
    context.add_cleanup(docker.restore, service)


def _close(connection) -> None:
    if connection.is_open:
        connection.close()
