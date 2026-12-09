Feature: Each service queue has its own dead-letter queue
  Each service queue dead-letters the messages a consumer rejects, through
  the exchange fennel.dead-letter, to its own dead-letter queue.

  Background:
    Given the broker reports the policy of each service queue

  @012-outcome-1
  Scenario: fennel.dead-letter is a durable direct exchange
    Then the broker holds an exchange fennel.dead-letter of type direct, durable and not auto-delete

  Scenario Outline: Each service queue has a durable quorum dead-letter queue, bound by the service queue's name
    Then the broker holds a queue <queue>.dead-letter, durable, with x-queue-type quorum
    And fennel.dead-letter binds <queue>.dead-letter with routing key <queue> and no other

    @012-outcome-2 @012-outcome-4
    Examples:
      | queue                    |
      | order.purchase.submitted |

    @012-outcome-3 @012-outcome-4
    Examples:
      | queue                  |
      | product.order.accepted |

  Scenario Outline: A policy dead-letters each service queue to its own dead-letter queue
    Then the effective policy of <queue> dead-letters through fennel.dead-letter with routing key <queue>, at least once, rejects publishes on overflow, and limits deliveries to 20
    And the effective policy of <queue>.dead-letter sets no dead-letter exchange
    And the arguments of <queue> are x-queue-type quorum and nothing else

    @012-outcome-5 @012-outcome-7 @012-outcome-8
    Examples:
      | queue                    |
      | order.purchase.submitted |

    @012-outcome-6 @012-outcome-7 @012-outcome-8
    Examples:
      | queue                  |
      | product.order.accepted |

  Scenario Outline: fennel.dead-letter routes by the service queue's name
    Given a test queue bound to fennel.dead-letter with routing key <queue>
    And a test queue bound to fennel.dead-letter with routing key <other queue>
    When a message with a marker is published to fennel.dead-letter with routing key <queue>
    Then the marked message reaches the test queue bound with <queue> exactly once
    And the marked message does not reach the test queue bound with <other queue>, which a message published with <other queue> reaches

    @012-outcome-9
    Examples:
      | queue                    | other queue              |
      | order.purchase.submitted | product.order.accepted   |
      | product.order.accepted   | order.purchase.submitted |

  Scenario Outline: A message rejected without requeue from a service queue reaches its dead-letter queue
    Given the <service> service is stopped, so <queue> has no consumer
    And a test queue bound to fennel.dead-letter with routing key <queue>
    And <queue> is emptied
    When a message with a marker is published to fennel.events with routing key <key>
    And the marked message is taken from <queue> and rejected without requeue
    Then the marked message reaches the test queue bound with <queue> exactly once, within 10 seconds

    @012-outcome-10
    Examples:
      | service | queue                    | key                |
      | order   | order.purchase.submitted | purchase.submitted |
      | product | product.order.accepted   | order.accepted     |

  @012-outcome-11
  Scenario: After the broker restarts on its volume, it holds the dead-letter topology
    When rabbitmq is recreated on the volume it already holds
    Then the broker reports the policy of each service queue
    And the broker holds an exchange fennel.dead-letter of type direct, durable and not auto-delete
    And for each service queue, the broker holds the dead-letter queue, its binding and the policies
