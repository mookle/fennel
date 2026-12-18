Feature: Checkout
  A checkout submits the user's cart as a Purchase. cart resolves the cart's
  lines with product, checks the stock, and publishes one purchase.submitted,
  which carries its own copy of each line and a zero shipping. It replies 202
  once the broker holds the event, and the user then has no cart. It replies
  404 for a user with no cart, 409 when product reports too little stock,
  and 502 when it cannot submit.

  @016-outcome-3
  Scenario: Adding an item to a cart publishes no purchase.submitted
    Given product resolves SKUs
    And cart is connected to the broker
    And a test queue bound to fennel.events with routing key purchase.submitted
    When a client adds an item to a user's cart
    Then the only purchase.submitted the test queue receives is the one a later checkout of the cart publishes

  @016-outcome-4 @020-outcome-1
  Scenario: A checkout replies 202 once its purchase.submitted is in the queue
    Given product resolves SKUs
    And cart is connected to the broker
    And a test queue bound to fennel.events with routing key purchase.submitted
    And user Ada's cart holds 2 of shop A's SKU
    When a client checks out user Ada's cart
    Then the checkout replies 202 with a lowercase UUIDv7 purchase_id
    And the test queue already holds the purchase.submitted with that purchase_id, and receives no other

  @007-outcome-10 @020-outcome-2 @020-outcome-3 @020-outcome-4
  Scenario: The purchase.submitted carries the cart's lines, each with its own copy of its SKU, and a zero shipping
    Given product resolves SKUs
    And cart is connected to the broker
    And a test queue bound to fennel.events with routing key purchase.submitted
    And user Ada's cart holds 2 of shop A's SKU
    And user Ada's cart also holds 3 of shop B's SKU
    When a client checks out user Ada's cart
    Then the checkout replies 202 with a lowercase UUIDv7 purchase_id
    And exactly one purchase.submitted with that purchase_id reaches the test queue
    And its lines are the lines of user Ada's cart, each with the fields of its SKU in product's SkuBatch example
    And its user_id is user Ada's, and its delivery address is the placeholder
    And its shipping is zero in the lines' currency, with one line for each SKU of the cart
    And every amount in it is a string with four decimal places

  @020-outcome-6
  Scenario: After a checkout the user has no cart, and the user's next add creates a new one
    Given product resolves SKUs
    And cart is connected to the broker
    And a test queue bound to fennel.events with routing key purchase.submitted
    And user Ada's cart holds 2 of shop A's SKU
    When a client checks out user Ada's cart
    Then the checkout replies 202 with a lowercase UUIDv7 purchase_id
    And exactly one purchase.submitted with that purchase_id reaches the test queue
    When a client checks out user Ada's cart
    Then the checkout replies 404 with the error code cart_not_found
    When a client adds 1 of shop B's SKU to user Ada's cart
    Then the add replies 201 with shop B's SKU id, its shop id and the quantity 1
    When a client checks out user Ada's cart
    Then the checkout replies 202 with a lowercase UUIDv7 purchase_id
    And the next purchase.submitted the test queue receives has that purchase_id, and holds only 1 of shop B's SKU

  @020-outcome-7
  Scenario: A checkout for a user with no cart replies 404, and publishes nothing
    Given product resolves SKUs
    And cart is connected to the broker
    And a test queue bound to fennel.events with routing key purchase.submitted
    And user Bob has no cart
    And user Ada's cart holds 2 of shop A's SKU
    When a client checks out user Bob's cart
    Then the checkout replies 404 with the error code cart_not_found
    And the test queue receives no purchase.submitted before the one a checkout of user Ada's cart publishes

  @020-outcome-10
  Scenario: A checkout of more of an SKU than product has available replies 409, and publishes nothing
    Given product resolves SKUs
    And cart is connected to the broker
    And a test queue bound to fennel.events with routing key purchase.submitted
    And user Ada's cart holds more of shop A's SKU than product has available
    And user Bob's cart holds 2 of shop A's SKU
    When a client checks out user Ada's cart
    Then the checkout replies 409 with the error code insufficient_stock
    And the checkout's details list only the id of shop A's SKU
    And the test queue receives no purchase.submitted before the one a checkout of user Bob's cart publishes

  @016-outcome-6 @016-outcome-14 @007-outcome-14 @007-outcome-15 @020-outcome-13
  Scenario Outline: A checkout replies 502 when cart cannot submit the Purchase, and exposes no password
    Given product resolves SKUs
    And a cart container of the scenario's own <broker>
    And user Ada's cart on that container holds 2 of shop A's SKU
    When a client checks out user Ada's cart on that container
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
