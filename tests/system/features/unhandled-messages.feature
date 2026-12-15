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
