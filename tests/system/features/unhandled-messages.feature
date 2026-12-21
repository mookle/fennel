Feature: Unhandled messages
  A message a service cannot handle reaches that service's own dead-letter
  queue, where an operator can inspect it, and is not lost.

  @016-outcome-8
  Scenario Outline: A message <service> cannot handle reaches <service>'s dead-letter queue
    When <message> is published to fennel.events with routing key <routing key>
    Then the message reaches <dead-letter queue>

    Examples:
      | service | message                                           | routing key        | dead-letter queue                    |
      | order   | a message that is not JSON                        | purchase.submitted | order.purchase.submitted.dead-letter |
      | order   | a message of another type                         | purchase.submitted | order.purchase.submitted.dead-letter |
      | product | an order.accepted with no order_id or purchase_id | order.accepted     | product.order.accepted.dead-letter   |

    @021-outcome-14
    Examples: a purchase.submitted that is not valid
      | service | message                                        | routing key        | dead-letter queue                    |
      | order   | a purchase.submitted with no lines             | purchase.submitted | order.purchase.submitted.dead-letter |
      | order   | a purchase.submitted whose line has no shop_id | purchase.submitted | order.purchase.submitted.dead-letter |

    @022-outcome-11
    Examples: an order.accepted that is not valid
      | service | message                                             | routing key    | dead-letter queue                  |
      | product | an order.accepted with no lines                     | order.accepted | product.order.accepted.dead-letter |
      | product | an order.accepted whose line has a quantity of 0    | order.accepted | product.order.accepted.dead-letter |
      | product | an order.accepted whose lines name one sku_id twice | order.accepted | product.order.accepted.dead-letter |
      | product | an order.accepted whose order_id is not a UUID      | order.accepted | product.order.accepted.dead-letter |

  @016-outcome-8
  Scenario: order publishes no order.accepted for a message of another type
    Given a test queue bound to fennel.events with routing key order.accepted
    When a message of another type is published to fennel.events with routing key purchase.submitted
    Then no order.accepted carries its purchase_id, before the order.accepted of a valid purchase.submitted published after it

  @016-outcome-9
  Scenario: A purchase.submitted reaches order's dead-letter queue when the broker keeps refusing its order.accepted
    Given a test queue that refuses every message, bound to fennel.events with routing key order.accepted
    When a valid purchase.submitted is published to fennel.events
    Then the purchase.submitted reaches order.purchase.submitted.dead-letter at its delivery limit

  @021-outcome-14
  Scenario Outline: order publishes no order.accepted for <message>
    Given a test queue bound to fennel.events with routing key order.accepted
    When <message> is published to fennel.events with routing key purchase.submitted
    Then no order.accepted carries its purchase_id, before the order.accepted of a valid purchase.submitted published after it

    Examples:
      | message                                        |
      | a purchase.submitted with no lines             |
      | a purchase.submitted whose line has no shop_id |
