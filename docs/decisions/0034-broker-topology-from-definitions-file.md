# 0034 - A definitions file declares the broker topology, with a queue for each consumer of an event

Status: Accepted

## Context

ADR-0006 makes RabbitMQ the event broker. Something must declare the exchange, the queues and their bindings, and the topology must decide how an event reaches its consumers.

## Decision

RabbitMQ loads its whole topology at start from a definitions file, `rabbitmq/definitions.json`, which `load_definitions` in the broker config names. No service declares the topology, and no step run by hand or by a script after start adds to it. The broker owns the topology, so it exists before any service connects, one file shows all of it, and no service carries declaration code.

One durable `topic` exchange, `fennel.events`, routes every event by its routing key, which is the event name. Because routing follows the event name, a later binding can match on a pattern without a change to the exchange.

Each consumer of an event has its own durable quorum queue, named `<consumer>.<event>` and bound to `fennel.events` with the event's routing key. Each consuming service therefore has its own queue for the event, and the routing key keeps the message free of its consumer.

We rejected these alternatives:

- **Each service declares what it uses when it connects**, with the producer declaring the exchange and the consumer its queue and binding. The services would then depend on starting in a set order.
- **A script declares the topology after the broker starts.** The topology would then depend on a step after start.
- **A direct exchange.** It routes exact keys, but it cannot match a pattern.
- **A fanout exchange for each event.** It means more exchanges.
- **A queue named after the event alone.** It serves only one consuming service for each event.

## Consequences

- The broker has its exchange, queues and bindings before any producer or consumer connects.
- A new event, or a new consumer of an event, needs a queue and a binding in the definitions file. A new consumer does not change the routing key.
- Loading the definitions file does not delete anything. A queue that the file no longer declares stays in the broker's data volume with its bindings, and receives matching messages until someone deletes the queue or removes the volume.
- The same file declares the broker users. Because it declares users, RabbitMQ creates no `guest` user.
