Feature: order runs as a service of the stack, on its own database
  order runs on its own Postgres, order-db, migrates it at start, and
  reports through its health check whether the database answers.

  @008-outcome-2
  Scenario: order and order-db report healthy
    Then order reports healthy
    And order-db reports healthy

  @008-outcome-12
  Scenario: order needs order-db alone to start
    Then the configuration makes order depend on order-db only, and order-db on nothing

  @008-outcome-3
  Scenario: order reports that it is healthy, to a client with no credentials
    When a client with no credentials asks order for its health, waiting up to 60 seconds for a 200
    Then the reply has status 200
    And the reply is JSON
    And the reply body is exactly {"status":"ok"}

  @008-outcome-4
  Scenario: order and order-db publish one port each, on loopback, on their default host ports unless told otherwise
    Then with no port variable set, order publishes its container port only, on loopback at its default host port
    And with no port variable set, order-db publishes its container port only, on loopback at its default host port
    And the stack publishes order's container port on loopback
    And the stack publishes order-db's container port on loopback

  @008-outcome-5
  Scenario: order runs as a user other than root
    Then the order service runs as a user other than root

  @008-outcome-6
  Scenario: order migrates its database, which holds no table of its own yet
    Then the order database holds schema_migrations and no other table in public

  @008-outcome-7 @008-outcome-8
  Scenario: order reports its database's absence, and recovers without a restart once it returns
    Given an order container on the stack's network, on a Postgres of the scenario's own
    And the container's health replies 200 within 60 seconds
    When the scenario's Postgres stops
    Then within 60 seconds the container's health replies 503 with exactly {"status":"unavailable"}, as JSON
    And order's healthcheck fails in the container
    When the scenario's Postgres starts again
    Then within 60 seconds the container's health replies 200 with exactly {"status":"ok"}, as JSON
    And the container has not restarted
    And order's healthcheck passes in the container

  @008-outcome-9
  Scenario: order exits when it cannot reach its database at start
    When the order image runs for up to 90 seconds with a database URL at which nothing listens
    Then it exited non-zero, and its output says "cannot reach the database"

  Scenario Outline: order refuses to start without a database URL
    When the order image runs for up to 90 seconds with FENNEL_ORDER_DSN <state>, and the other variables it needs set
    Then it exited non-zero, and its output names FENNEL_ORDER_DSN

    @008-outcome-10
    Examples:
      | state          |
      | unset          |
      | empty          |
      | several spaces |
      | a tab          |
