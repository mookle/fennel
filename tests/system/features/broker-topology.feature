Feature: The broker runs with the topology from its definitions file
  RabbitMQ runs as one service, rabbitmq, which loads its exchanges, queues,
  bindings and users from a definitions file at start.

  @006-outcome-1
  Scenario: rabbitmq reports healthy
    Then rabbitmq reports healthy

  @006-outcome-2
  Scenario: The management API answers
    Then the management API's overview replies 200 within 30 seconds

  @006-outcome-3
  Scenario: rabbitmq publishes its management port alone, on loopback
    Then with no port variable set, rabbitmq publishes its container port only, on loopback at its default host port
    And with no port variable set, no service publishes the AMQP port
    And the stack publishes rabbitmq's container port on loopback

  @006-outcome-4
  Scenario: fennel.events is a durable topic exchange
    Then the broker holds an exchange fennel.events of type topic, durable and not auto-delete

  Scenario Outline: Each service queue is a durable quorum queue
    Then the broker holds a queue <queue>, durable, with x-queue-type quorum

    @006-outcome-5
    Examples:
      | queue                    |
      | order.purchase.submitted |

    @006-outcome-6
    Examples:
      | queue                  |
      | product.order.accepted |

  Scenario Outline: A message reaches the queue bound with its routing key, and not the other
    Given a test queue bound to fennel.events with routing key <key>
    And a test queue bound to fennel.events with routing key <other key>
    Then fennel.events binds <queue> with routing key <key> and no other
    When a message with a marker is published to fennel.events with routing key <key>
    Then the marked message reaches the test queue bound with <key> exactly once
    And the marked message does not reach the test queue bound with <other key>, which a message published with <other key> reaches

    @006-outcome-7
    Examples:
      | key                | queue                    | other key      |
      | purchase.submitted | order.purchase.submitted | order.accepted |

    @006-outcome-8
    Examples:
      | key            | queue                  | other key          |
      | order.accepted | product.order.accepted | purchase.submitted |

  @006-outcome-9
  Scenario: The broker's users are the services and dev, and no guest
    Then the broker's users are exactly cart, dev, order and product

  Scenario Outline: Each service user authenticates, and may configure, write and read anything on the vhost
    Then <user> authenticates with its password
    And <user> has configure, write and read .* on the vhost, and no tags

    @006-outcome-10 @006-outcome-11
    Examples:
      | user    |
      | cart    |
      | order   |
      | product |

  @006-outcome-12
  Scenario: dev is the administrator
    Then dev has the administrator tag
    And dev authenticates with its password
