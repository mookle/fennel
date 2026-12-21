Feature: Stock falls when a shop accepts an Order
  Each order.accepted lowers the stock of each of its SKUs by the quantity of
  its line, once for each Order. A line whose SKU does not exist is skipped,
  and the rest of the Order still lowers the stock.

  Background:
    Given product resolves SKUs
    And order and product have handled every message published before
    And the available quantity of shop A's SKU and of shop B's SKU, as product reports it

  @022-outcome-1
  Scenario: An order.accepted lowers the stock of each of its SKUs by the quantity of its line
    When an order.accepted with 2 of shop A's SKU and 3 of shop B's SKU is published to fennel.events
    Then the available quantity of each SKU falls by the quantity ordered

  @022-outcome-7
  Scenario: An order.accepted delivered twice lowers the stock once
    When an order.accepted with 2 of shop A's SKU is published to fennel.events twice
    And an order.accepted with 3 of shop B's SKU is published to fennel.events after it
    Then the available quantity of each SKU falls by the quantity ordered

  @022-outcome-5
  Scenario: A line whose SKU does not exist is skipped, and the rest of the Order lowers the stock
    When an order.accepted with 2 of an SKU product lacks and 3 of shop A's SKU is published to fennel.events
    Then the available quantity of each SKU falls by the quantity ordered
    And the order.accepted does not reach product.order.accepted.dead-letter, before an order.accepted that is not valid published after it
