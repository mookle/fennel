Feature: Checkout publishes purchase.submitted
  On checkout, cart publishes one fixed purchase.submitted message to
  fennel.events, waits for the broker's confirm, and only then replies 202.
  When the broker does not take the message, checkout replies 502.

  Background:
    Given cart accepts checkouts
    And a test queue bound to fennel.events with routing key purchase.submitted

  @007-outcome-1 @007-outcome-2
  Scenario: A checkout replies 202 with the fixed purchase id, and publishes one message
    When a client checks out the fixed cart
    Then the checkout replied 202 with exactly the fixed purchase_id
    And exactly one purchase.submitted reaches the test queue

  @007-outcome-3 @007-outcome-4 @007-outcome-5 @007-outcome-6 @007-outcome-7 @007-outcome-8 @007-outcome-9 @007-outcome-10
  Scenario: The message carries the crystallised Purchase in the shared envelope
    When a client checks out the fixed cart
    Then exactly one purchase.submitted reaches the test queue
    And the message went to fennel.events with routing key purchase.submitted
    And the message is persistent JSON of type purchase.submitted, with the envelope id as its message id
    And the message's envelope holds exactly id, type, occurred_at, version and data, of type purchase.submitted, version 1, at or after the checkout
    And the message's data carries the fixed purchase_id
    And the message's lines copy the two SKUs of product's SkuBatch example
    And the message's shipping copies product's ShippingQuote example, in GBP
    And every amount in the message is a string with four decimal places

  @007-outcome-11
  Scenario: The message is in the queue when the 202 arrives
    When a client checks out the fixed cart
    Then the checkout replied 202 with exactly the fixed purchase_id
    And the test queue holds the purchase.submitted at once

  @007-outcome-14 @007-outcome-15
  Scenario Outline: A cart that cannot reach the broker starts, reports healthy and replies 502 to a checkout
    Given a cart container on the stack's network whose AMQP URL <amqp setting>
    Then the container logs "cannot connect to the broker" within 30 seconds
    When a client checks out the fixed cart on that container
    Then the checkout replied 502 with the error code broker_unavailable
    And the checkout's reply does not hold the container's AMQP password
    And the container's log does not hold its AMQP password

    @007-outcome-12
    Examples: No broker
      | amqp setting                           |
      | names a host at which nothing listens |

    @007-outcome-13
    Examples: A wrong password
      | amqp setting                              |
      | holds the cart user with a wrong password |

  @007-outcome-16
  Scenario: cart reconnects after the broker drops its connection, without a restart
    Given a cart container on the stack's network with the AMQP URL compose.yaml gives cart
    When the broker closes the container's connection
    Then the container opens a new connection within 30 seconds
    And the container logs "lost the connection to the broker" within 30 seconds
    And a checkout on the container replies 202 within 30 seconds
    And exactly one purchase.submitted reaches the test queue
    And the message's data carries the fixed purchase_id
    And the container has not restarted
    And the container's log does not hold its AMQP password

  Scenario Outline: cart refuses to start without a broker URL
    When the cart image runs for up to 60 seconds with FENNEL_CART_AMQP_URL <state>, and the other variables it needs set
    Then it exited non-zero, and its output names FENNEL_CART_AMQP_URL

    @007-outcome-17
    Examples:
      | state          |
      | unset          |
      | empty          |
      | several spaces |

  @007-outcome-18
  Scenario: Creating a cart and adding an item publish nothing, and keep their replies
    When a client creates a cart and adds 2 of SKU C to the fixed cart
    Then the create replied 201 with exactly the fixed cart id
    And the add replied 201, echoing SKU C and the number 2
    And no message reaches the test queue but the one a later checkout publishes
