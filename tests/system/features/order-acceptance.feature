Feature: Order acceptance
  order splits each Purchase into one Order for each shop, accepts each, and
  publishes one order.accepted for each. A Purchase delivered again creates
  nothing, and order publishes the order.accepted of its Orders again.

  @016-outcome-7 @010-outcome-4 @010-outcome-5 @010-outcome-15 @021-outcome-1 @021-outcome-7
  Scenario: A checkout leads to exactly one order.accepted for each shop of its Purchase
    Given product resolves SKUs
    And cart is connected to the broker
    And a test queue bound to fennel.events with routing key purchase.submitted
    And a test queue bound to fennel.events with routing key order.accepted
    And order has handled every Purchase submitted before
    And user Ada's cart holds 1 of shop A's SKU
    And user Ada's cart also holds 2 of shop B's SKU
    When a client checks out user Ada's cart
    Then the checkout replies 202 with a lowercase UUIDv7 purchase_id
    And exactly one purchase.submitted with that purchase_id reaches the test queue
    And exactly one order.accepted for each shop of the purchase.submitted reaches the test queue
    And each order.accepted carries that purchase_id, a lowercase UUIDv7 order_id of its own, and the SKU ids and quantities of its shop's lines
    And each order.accepted gives one time as both its accepted_at and its occurred_at, and has a lowercase UUIDv7 envelope id of its own

  @021-outcome-13
  Scenario: A Purchase delivered twice leads to two order.accepted for each shop, the same but for the envelope id
    Given a test queue bound to fennel.events with routing key order.accepted
    When a valid purchase.submitted is published to fennel.events twice
    Then exactly two order.accepted for each shop of the purchase.submitted carry its purchase_id
    And the two for each shop carry the same order_id, accepted_at, occurred_at and lines, and envelope ids of their own

  @021-outcome-11
  Scenario: A second purchase.submitted with the same purchase_id and other lines changes no Order
    Given a test queue bound to fennel.events with routing key order.accepted
    When a valid purchase.submitted is published to fennel.events
    And a purchase.submitted with the same purchase_id and other lines is published to fennel.events
    Then exactly two order.accepted for each shop of the first purchase.submitted carry its purchase_id
    And each of them carries the SKU ids and quantities of its shop's lines in the first purchase.submitted
