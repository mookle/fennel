Feature: Checkout
  A checkout submits the Purchase. cart publishes one purchase.submitted,
  which carries its own copy of each line and of the shipping, and replies
  202 once the broker holds it. It replies 502 when it cannot submit.

  @016-outcome-3
  Scenario: Creating a cart and adding an item publish no purchase.submitted
    Given product resolves SKUs
    And cart is connected to the broker
    And a test queue bound to fennel.events with routing key purchase.submitted
    When a client creates a cart and adds an item to it
    Then the only purchase.submitted the test queue receives is the one a later checkout publishes

  @016-outcome-4
  Scenario: A checkout replies 202 once its purchase.submitted is in the queue
    Given cart is connected to the broker
    And a test queue bound to fennel.events with routing key purchase.submitted
    When a client checks out a cart
    Then the checkout replies 202 with a lowercase UUIDv7 purchase_id
    And the test queue already holds the purchase.submitted with that purchase_id, and receives no other

  @016-outcome-5 @007-outcome-8 @007-outcome-9 @007-outcome-10
  Scenario: The purchase.submitted carries its own copy of each line and of the shipping
    Given cart is connected to the broker
    And a test queue bound to fennel.events with routing key purchase.submitted
    When a client checks out a cart
    Then the checkout replies 202 with a lowercase UUIDv7 purchase_id
    And exactly one purchase.submitted with that purchase_id reaches the test queue
    And its lines match product's SkuBatch example
    And its shipping matches product's ShippingQuote example
    And every amount in it is a string with four decimal places

  @016-outcome-6 @016-outcome-14 @007-outcome-14 @007-outcome-15
  Scenario Outline: A checkout replies 502 when cart cannot submit the Purchase, and exposes no password
    Given a cart container of the scenario's own <broker>
    When a client checks out a cart on that container
    Then the checkout replies 502 with the error code broker_unavailable
    And the checkout's reply does not hold the container's broker password
    And the container's log reports that it cannot connect to the broker, and does not hold its broker password

    Examples: No broker
      | broker                    |
      | with no broker to reach   |

    @007-outcome-13
    Examples: A refused password
      | broker                                   |
      | whose broker password the broker refuses |
