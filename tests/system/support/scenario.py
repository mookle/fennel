"""What one scenario holds: its AMQP channel, and the containers it starts.
Each goes when the scenario ends, whether it passed or failed, through
behave's cleanups."""

from support import broker, docker


def begin(context) -> None:
    """Called before each scenario."""
    context.containers = docker.Containers()
    context.add_cleanup(context.containers.remove_all)
    # The container of the scenario's own that its steps address, once it
    # starts one (support/services.py).
    context.container = None
    context.replies = {}
    # The user id behind each user the scenario names, each of its own
    # (support/services.py, new_user).
    context.users = {}
    # The quantity of each shop's SKU that the run's cart holds for each
    # user id, as the scenario's adds left it (features/steps/cart.py).
    context.held = {}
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


def _close(connection) -> None:
    if connection.is_open:
        connection.close()
