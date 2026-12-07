# 0036 - Each service queue has its own dead-letter queue, set by policy

Status: Accepted

## Context

ADR-0006 chose RabbitMQ for its durable, acknowledged delivery. A consumer can still receive a message that it cannot handle. If the consumer acks that message, or rejects it from a queue with no dead-letter exchange, the broker discards it. We want to keep such a message where an operator can inspect it.

ADR-0034 puts the whole topology in a definitions file. RabbitMQ never changes the arguments of a queue that already exists, and the service queues already exist in the broker's data volume.

## Decision

Each service queue has its own durable quorum queue for dead messages, named `<queue>.dead-letter`. A durable `direct` exchange, `fennel.dead-letter`, feeds these queues, and each binding uses the service queue's name as its routing key. Each dead message therefore sits beside the name of the service that failed to handle it.

A broker policy for each service queue sets the dead-lettering, and its pattern matches that queue alone. The policy sets the dead-letter routing key to the queue's name. Without it, a dead message keeps its original routing key, and two consumers of one event would share their dead messages.

A consumer rejects a malformed message without requeue, and does not ack it. The broker also dead-letters a message that passes the delivery limit. The policy states that limit as 20, which is the RabbitMQ 4 default.

Dead-lettering is `at-least-once`, so a message is not lost between its service queue and its dead-letter queue. RabbitMQ offers this only on quorum queues, and requires the `reject-publish` overflow behaviour on the source queue.

Nothing consumes the dead-letter queues. An operator inspects them in the management UI.

We rejected these alternatives:

- **One dead-letter queue for every service.** The dead messages of all services would mix in one place.
- **Queue arguments such as `x-dead-letter-exchange`.** The new arguments would clash with the existing queues, so we would have to delete the data volume. A policy can change at any time.
- **Acking a malformed message.** The message would be lost.

## Consequences

- A new service queue needs a dead-letter queue, a binding and a policy in the definitions file.
- A dead message stays in its dead-letter queue until someone removes it by hand. No TTL or length limit applies, and no tool moves it back.
- At-least-once dead-lettering can deliver a dead message to its dead-letter queue more than once.
