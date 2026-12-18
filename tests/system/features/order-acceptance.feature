Feature: Order acceptance
  order splits each Purchase into one Order for each shop, accepts each, and
  publishes one order.accepted for each.

  @016-outcome-7 @010-outcome-2 @010-outcome-3 @010-outcome-4 @010-outcome-5 @010-outcome-6 @010-outcome-15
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
