Feature: Checkout
  A checkout submits the Purchase. cart publishes one purchase.submitted,
  which carries its own copy of each line and of the shipping, and replies
  202 once the broker holds it. It replies 502 when it cannot submit.

  @016-outcome-3
  Scenario: Adding an item to a cart publishes no purchase.submitted
    Given product resolves SKUs
    And cart is connected to the broker
    And a test queue bound to fennel.events with routing key purchase.submitted
    When a client adds an item to a user's cart
    Then the only purchase.submitted the test queue receives is the one a later checkout publishes

  @016-outcome-4
  Scenario: A checkout replies 202 once its purchase.submitted is in the queue
    Given cart is connected to the broker
    And a test queue bound to fennel.events with routing key purchase.submitted
    When a client checks out a user's cart
    Then the checkout replies 202 with a lowercase UUIDv7 purchase_id
    And the test queue already holds the purchase.submitted with that purchase_id, and receives no other

  @019-outcome-13
  Scenario: A checkout replies 202 with the fixed purchase_id for a user with a cart and for one without, and leaves the cart unchanged
    Given product resolves SKUs
    And cart is connected to the broker
    And a test queue bound to fennel.events with routing key purchase.submitted
    And user Ada's cart holds 2 of shop A's SKU
    And user Bob has no cart
    When a client checks out user Ada's cart
    Then the checkout replies 202 with the purchase_id of cart's PurchaseSubmittedExample
    And exactly one purchase.submitted with that purchase_id reaches the test queue
    When a client checks out user Bob's cart
    Then the checkout replies 202 with the purchase_id of cart's PurchaseSubmittedExample
    And exactly one purchase.submitted with that purchase_id reaches the test queue
    When a client adds 1 of shop A's SKU to user Ada's cart
    Then the add replies 201 with shop A's SKU id, its shop id and the quantity 3

  @016-outcome-5 @007-outcome-8 @007-outcome-9 @007-outcome-10
  Scenario: The purchase.submitted carries its own copy of each line and of the shipping
    Given cart is connected to the broker
    And a test queue bound to fennel.events with routing key purchase.submitted
    When a client checks out a user's cart
    Then the checkout replies 202 with a lowercase UUIDv7 purchase_id
    And exactly one purchase.submitted with that purchase_id reaches the test queue
    And its lines match product's SkuBatch example
    And its shipping matches product's ShippingQuote example
    And every amount in it is a string with four decimal places

  @016-outcome-6 @016-outcome-14 @007-outcome-14 @007-outcome-15 @019-outcome-13
  Scenario Outline: A checkout replies 502 when cart cannot submit the Purchase, and exposes no password
    Given a cart container of the scenario's own <broker>
    When a client checks out a user's cart on that container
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
