Feature: order consumes purchase.submitted
  order consumes purchase.submitted from order.purchase.submitted. For each
  valid message it publishes two fixed order.accepted messages to
  fennel.events, one for each shop of cart's fixed Purchase, each with the
  incoming purchase_id. It rejects any other message without requeue, so the
  broker dead-letters it.

  Background:
    Given order holds one consumer on order.purchase.submitted

  @010-outcome-1
  Scenario: order holds one consumer on its queue
    Then order holds exactly one consumer on order.purchase.submitted

  @010-outcome-2 @010-outcome-3 @010-outcome-4 @010-outcome-5 @010-outcome-6 @010-outcome-7 @010-outcome-8 @010-outcome-9 @010-outcome-10
  Scenario: A valid message leads to one order.accepted for each shop
    Given a test queue bound to fennel.events with routing key order.accepted
    When a valid purchase.submitted with a new purchase_id is published to fennel.events
    Then exactly two order.accepted with that purchase_id reach the test queue
    And the two are for shop_42 and shop_7
    And each carries the purchase_id
    And their order_ids are distinct lowercase UUIDv7s
    And each carries the fixed lines of its shop
    And each one's data holds every field the order.accepted schema requires
    And each envelope holds exactly id, type, occurred_at, version and data, of type order.accepted, version 1, with distinct ids, accepted at or after the publish
    And each is persistent JSON of type order.accepted, with the envelope id as its message id
    And each went to fennel.events with routing key order.accepted

  @010-outcome-11
  Scenario: order acks a valid message once the broker has confirmed both order.accepted messages
    Given a test queue bound to fennel.events with routing key order.accepted
    When a valid purchase.submitted with a new purchase_id is published to fennel.events
    Then exactly two order.accepted with that purchase_id reach the test queue
    And order.purchase.submitted holds no message, ready or unacknowledged, within 30 seconds

  @010-outcome-12
  Scenario: order logs a valid message once, at info level, with its id, type and purchase_id
    Given a test queue bound to fennel.events with routing key order.accepted
    When a valid purchase.submitted with a new purchase_id is published to fennel.events
    Then exactly two order.accepted with that purchase_id reach the test queue
    And order's log holds exactly one line naming the purchase_id, at info level, with the event's id and type

  @010-outcome-13
  Scenario: A message that is not JSON is logged once as a warning, and the broker dead-letters it
    Given a test queue bound to fennel.dead-letter with routing key order.purchase.submitted
    When a message that is not JSON is published to fennel.events with routing key purchase.submitted
    Then the message reaches the test queue within 30 seconds, dead-lettered with routing key order.purchase.submitted
    And order's log holds exactly one line naming the message's marker, at warning level

  @010-outcome-13
  Scenario: A message of another type is logged once as a warning, publishes nothing, and the broker dead-letters it
    Given a test queue bound to fennel.dead-letter with routing key order.purchase.submitted
    And a test queue bound to fennel.events with routing key order.accepted
    When a message of another type, with a new purchase_id, is published to fennel.events with routing key purchase.submitted
    Then the message reaches the test queue within 30 seconds, dead-lettered with routing key order.purchase.submitted
    And order's log holds exactly one line naming the message's marker, at warning level
    And no order.accepted carries its purchase_id, before the two of a valid message published after it

  @010-outcome-14
  Scenario: order requeues a message whose order.accepted the broker nacks
    Given a test queue that refuses every message, bound to fennel.events with routing key order.accepted
    When a valid purchase.submitted with a new purchase_id is published to fennel.events
    Then order's log names the purchase_id on at least 2 lines within 30 seconds, since the broker delivers the message again
    When the test queue that refuses every message is deleted
    Then order.purchase.submitted holds no message, ready or unacknowledged, within 60 seconds

  @010-outcome-15
  Scenario: A checkout on cart leads to an order.accepted for each shop, with the purchase_id checkout returned
    Given cart accepts checkouts
    And a test queue bound to fennel.events with routing key order.accepted
    When a client checks out the fixed cart
    Then the checkout replied 202 with exactly the fixed purchase_id
    And within 30 seconds, an order.accepted for shop_42 and one for shop_7 carry that purchase_id

  @010-outcome-16 @010-outcome-19
  Scenario: An order with no broker to reach starts, reports healthy, and logs each side's failure once
    Given an order container on the stack's network whose AMQP URL names a host at which nothing listens
    And the container's health replies 200 within 60 seconds
    When 12 seconds pass
    Then the container's log holds "consumer cannot connect to the broker" on exactly one line
    And the container's log holds "publisher cannot connect to the broker" on exactly one line
    And the container still runs, and has not restarted
    And the container's log does not hold its AMQP password
    And order's log does not hold its AMQP password

  Scenario Outline: order refuses to start without a broker URL
    When the order image runs for up to 60 seconds with FENNEL_ORDER_AMQP_URL <state>, and the other variables it needs set
    Then it exited non-zero, and its output names FENNEL_ORDER_AMQP_URL

    @010-outcome-18
    Examples:
      | state          |
      | unset          |
      | empty          |
      | several spaces |

  @010-outcome-17 @010-outcome-19
  Scenario: order reconnects after the broker drops both its connections, without a restart
    Given a test queue bound to fennel.events with routing key order.accepted
    And an order container on the stack's network with the AMQP URL compose.yaml gives order
    And the container's health replies 200 within 60 seconds
    When the broker closes both of the container's connections
    Then the container opens two new connections within 30 seconds
    When 6 valid purchase.submitted with new purchase_ids are published to fennel.events
    Then the container consumed at least one of them, and two order.accepted carry each it consumed
    And the container has not restarted
    And the container's log does not hold its AMQP password
