Feature: The demo flow
  A buyer lists the catalogue, adds SKUs from two shops to a cart and submits
  the Purchase. Each shop accepts its Order, and the stock of each SKU falls
  by the quantity ordered. This is the end-to-end smoke test: it observes the
  stack and sets up none of it.

  Background:
    Given cart is connected to the broker
    And order and product have handled every message published before

  @017-outcome-1 @017-outcome-2 @017-outcome-3 @017-outcome-4 @018-outcome-11
  Scenario: A buyer's Purchase from two shops is accepted by each, and lowers the stock
    Given a test queue bound to fennel.events with routing key purchase.submitted
    And a test queue bound to fennel.events with routing key order.accepted
    And the available quantity of shop A's SKU and of shop B's SKU, as product reports it
    When a client lists the catalogue
    Then the list replies 200 and holds the product of shop A's SKU and of shop B's SKU
    When a client adds 2 of shop A's SKU and 3 of shop B's SKU to a cart and checks it out
    Then the checkout replies 202 with a lowercase UUIDv7 purchase_id
    And exactly one purchase.submitted with that purchase_id reaches the test queue
    And its lines are the SKUs and quantities the client added, each with its shop
    And exactly one order.accepted for each of the two shops carries that purchase_id
    And each carries the SKU ids and quantities the client added for its shop
    And the available quantity of each SKU falls by the quantity ordered
