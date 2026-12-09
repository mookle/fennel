Feature: product consumes order.accepted
  product consumes the queue product.order.accepted. It logs each valid
  order.accepted message at info level and acks it, and rejects any other
  message without requeue, so the broker dead-letters it. The consumer runs
  beside the HTTP server, connects in the background, and reconnects after a
  lost connection.

  Background:
    Given product holds one consumer on product.order.accepted

  @011-outcome-1
  Scenario: product holds one consumer on its queue
    Then product holds exactly one consumer on product.order.accepted

  @011-outcome-2
  Scenario: product logs a valid message once, at info level, with its ids
    When a valid order.accepted with a new order_id is published to fennel.events
    Then product's log holds exactly one line for the order_id, at info level, with the event's id, type, order_id and purchase_id

  @011-outcome-3
  Scenario: product acks a valid message once it has logged it
    When a valid order.accepted with a new order_id is published to fennel.events
    Then product's log holds exactly one line for the order_id, at info level, with the event's id, type, order_id and purchase_id
    And product.order.accepted holds no message, ready or unacknowledged, within 30 seconds

  @011-outcome-4
  Scenario: product logs a message that is not valid once as a warning, and the broker dead-letters it
    Given a test queue bound to fennel.dead-letter with routing key product.order.accepted
    When an order.accepted with no order_id or purchase_id is published to fennel.events
    Then product's log holds exactly one line for the message id, at warning level
    And the message reaches the test queue within 15 seconds

  @011-outcome-5 @011-outcome-10
  Scenario: product serves batch reads while it consumes
    When a caller with the dev token asks product to resolve one SKU id that the example lacks
    Then the reply has status 200
    And product holds exactly one consumer on product.order.accepted
    And product's log does not hold its AMQP password

  @011-outcome-6 @011-outcome-10
  Scenario: A product with no broker to reach starts, serves, and logs its failure once
    Given a product container on the stack's network whose AMQP URL names a host at which nothing listens
    Then the container serves batch reads within 60 seconds
    And the container logs "cannot connect to the broker" within 30 seconds
    And after 7 seconds more, the container's log holds "cannot connect to the broker" exactly once
    And the container's log does not hold its AMQP password

  @011-outcome-7 @011-outcome-10
  Scenario: product reconnects after the broker drops its connection, without a restart
    Given a product container on the stack's network with the AMQP URL compose.yaml gives product
    And the container serves batch reads within 60 seconds
    When the broker closes the container's connection
    Then the container opens a new connection within 30 seconds
    And the container logs "lost the connection to the broker" within 30 seconds
    And the container holds exactly one consumer on product.order.accepted within 30 seconds
    And the container logs one of up to 10 valid order.accepted published one a second
    And the container has not restarted
    And the container's log does not hold its AMQP password

  Scenario Outline: product refuses to start without a broker URL
    When the product image runs for up to 60 seconds with FENNEL_PRODUCT_AMQP_URL <state>, and the other variables it needs set
    Then it exited non-zero, and its output names FENNEL_PRODUCT_AMQP_URL

    @011-outcome-8
    Examples:
      | state          |
      | unset          |
      | empty          |
      | several spaces |

  @011-outcome-9 @011-outcome-10
  Scenario: On SIGTERM, product finishes what it holds and exits 0 within 8 seconds
    Given a product container on the stack's network with the AMQP URL compose.yaml gives product
    And the container serves batch reads within 60 seconds
    And the container logs "connected to the broker" within 30 seconds
    And the container holds exactly one consumer on product.order.accepted within 30 seconds
    When 6 valid order.accepted are published to fennel.events, and the container gets SIGTERM
    Then the container exits 0 within 8 seconds of the signal
    And within 20 seconds, the container or the Compose product has logged each of the 6
    And the container's log does not hold its AMQP password

  @011-outcome-10
  Scenario: product keeps a wrong broker password out of its log
    Given a product container on the stack's network whose AMQP URL holds the product user with a wrong password
    And the container serves batch reads within 60 seconds
    Then the container logs "cannot connect to the broker" within 30 seconds
    And the container's log does not hold its AMQP password
    And product's log does not hold its AMQP password
