Feature: The demo flow
  A buyer lists the catalogue, adds SKUs from two shops to a cart and submits
  the Purchase. Each shop accepts its Order, and the stock of each SKU falls
  by the quantity ordered. This feature observes the stack and sets up none of it.

  Background:
    Given cart is connected to the broker
    And order and product have handled every message published before

  @017-outcome-1 @018-outcome-11
  Scenario: The catalogue lists the product of each SKU the buyer will add
    When a client lists the catalogue
    Then the list replies 200 and holds the product of shop A's SKU and of shop B's SKU

  @pending @017-outcome-2
  Scenario: The Purchase holds the SKUs and quantities the buyer added
    Given a test queue bound to fennel.events with routing key purchase.submitted
    When a client adds 2 of shop A's SKU and 3 of shop B's SKU to a cart and checks it out
    Then the checkout replies 202 with a lowercase UUIDv7 purchase_id
    And exactly one purchase.submitted with that purchase_id reaches the test queue
    And its lines are the SKUs and quantities the client added, each with its shop

  @pending @017-outcome-3
  Scenario: Each shop accepts one Order holding its own lines
    Given a test queue bound to fennel.events with routing key order.accepted
    When a client adds 2 of shop A's SKU and 3 of shop B's SKU to a cart and checks it out
    Then exactly one order.accepted for each of the two shops carries that purchase_id
    And each carries the SKU ids and quantities the client added for its shop

  @pending @017-outcome-4
  Scenario: The stock of each SKU falls by the quantity ordered
    Given the available quantity of shop A's SKU and of shop B's SKU, as product reports it
    When a client adds 2 of shop A's SKU and 3 of shop B's SKU to a cart and checks it out
    Then the available quantity of each SKU falls by the quantity ordered
