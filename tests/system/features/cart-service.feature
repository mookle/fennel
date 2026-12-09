Feature: cart runs as a service of the stack
  cart answers its health check without credentials, publishes its port on
  loopback only, runs as a user other than root, and needs no other service
  to start.

  @001-outcome-2 @001-outcome-3 @001-outcome-4 @002-outcome-9
  Scenario: cart reports that it is healthy, to a client with no credentials
    When a client with no credentials asks cart for its health, waiting up to 60 seconds for a 200
    Then the reply has status 200
    And the reply is JSON
    And the reply body is exactly {"status":"ok"}

  @001-outcome-5
  Scenario: cart publishes its port on loopback, on its default host port unless told otherwise
    Then the stack publishes cart's container port on loopback
    And with no port variable set, cart publishes its container port only, on loopback at its default host port

  @001-outcome-6
  Scenario: cart runs as a user other than root
    Then the cart service runs as a user other than root

  @001-outcome-7
  Scenario: cart starts with no other service running
    Then the configuration gives cart no dependency on another service
