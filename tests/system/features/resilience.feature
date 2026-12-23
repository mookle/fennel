Feature: Resilience
  Each service starts and serves with no broker to reach, and resumes its
  work after the broker closes its connections. order recovers from the loss
  of its database, and waits it out without losing a purchase.submitted.
  product waits out the loss of its own without losing an order.accepted, and
  finishes its work on SIGTERM.

  @016-outcome-10 @016-outcome-14
  Scenario Outline: <service> starts and serves with no broker to reach, and keeps its broker password out of its log
    Given product resolves SKUs
    And a <service> container of the scenario's own with no broker to reach
    Then the container replies <status> to <request>
    And the container's log reports that it cannot connect to the broker, and does not hold its broker password

    Examples: cart
      | service | status | request |
      | cart    | 201    | an add  |

    @010-outcome-16 @010-outcome-19
    Examples: order
      | service | status | request          |
      | order   | 200    | a health request |

    @011-outcome-6 @011-outcome-10
    Examples: product
      | service | status | request      |
      | product | 200    | a batch read |

  @016-outcome-11 @016-outcome-14
  Scenario Outline: <service> resumes its work after the broker closes its connections, without a restart
    Given product resolves SKUs
    And <service> is connected to the broker
    When the broker closes <service>'s connections
    Then <service> opens new connections to the broker, without a restart
    And <work>
    And <service>'s log reports the lost connection, and does not hold its broker password

    @007-outcome-16
    Examples: cart
      | service | work                                                                |
      | cart    | a checkout on cart replies 202 and publishes its purchase.submitted |

    @010-outcome-17 @010-outcome-19
    Examples: order
      | service | work                                                                 |
      | order   | order publishes an order.accepted for each shop of a new Purchase |

    @011-outcome-7 @011-outcome-10
    Examples: product
      | service | work                              |
      | product | product logs a new order.accepted |

  @016-outcome-12 @008-outcome-8
  Scenario: order reports the loss of its database, and recovers without a restart
    Given an order container of the scenario's own, on a Postgres of the scenario's own
    And the container replies 200 to a health request
    When the scenario's Postgres stops
    Then the container replies 503 to a health request
    When the scenario's Postgres starts again
    Then the container replies 200 to a health request
    And the container has not restarted

  @016-outcome-13 @011-outcome-9
  Scenario: On SIGTERM, product exits 0 within 8 seconds, and every order.accepted it was sent is logged
    Given a product container of the scenario's own, consuming product.order.accepted
    When order.accepted messages are published to fennel.events, and the container gets SIGTERM straight after
    Then the container exits 0 within 8 seconds of the signal
    And the container or the run's product logs each of those order.accepted

  @024-outcome-4 @slow
  Scenario: product waits out an outage of its database, and each order.accepted published during it lowers the stock once
    Given product resolves SKUs
    And order and product have handled every message published before
    And the available quantity of shop A's SKU and of shop B's SKU, as product reports it
    When product's database stops
    And several order.accepted, each with 1 of shop A's SKU and 2 of shop B's SKU, are published to fennel.events
    And product logs that it waits for its database, with one of them in hand
    And product's database starts again
    Then the available quantity of each SKU falls by the quantity ordered
    And none of those order.accepted reaches product.order.accepted.dead-letter, before an order.accepted that is not valid published after them

  @024-outcome-6
  Scenario: On SIGTERM while it waits for its database, product exits 0 within 8 seconds, and the order.accepted in hand goes back to product.order.accepted
    Given a product container of the scenario's own, on a Postgres of the scenario's own, consuming product.order.accepted
    When the scenario's Postgres stops
    And order.accepted messages are published to fennel.events until the container waits for its database
    And the container gets SIGTERM
    Then the container exits 0 within 8 seconds of the signal
    And the run's product logs the order.accepted the container held

  @025-outcome-4 @slow
  Scenario: order waits out an outage of its database, and each purchase.submitted published during it becomes one Order per shop
    Given a test queue bound to fennel.events with routing key order.accepted
    And order has handled every Purchase submitted before
    When order's database stops
    And several valid purchase.submitted are published to fennel.events
    And order logs that it waits for its database, with one of them in hand
    And order's database starts again
    Then exactly one order.accepted for each shop of each of those purchase.submitted reaches the test queue
    And none of those purchase.submitted reaches order.purchase.submitted.dead-letter, before a purchase.submitted that is not valid published after them

  @025-outcome-7
  Scenario: On SIGTERM while it waits for its database, order exits within 8 seconds, and the purchase.submitted in hand goes back to order.purchase.submitted
    Given a test queue bound to fennel.events with routing key order.accepted
    And an order container of the scenario's own, on a Postgres of the scenario's own, consuming order.purchase.submitted
    When the scenario's Postgres stops
    And purchase.submitted messages are published to fennel.events until the container waits for its database, and more after it does
    And the container gets SIGTERM
    Then the container exits 0 within 8 seconds of the signal
    And the run's order publishes an order.accepted for each shop of the purchase.submitted the container held
