Feature: cart's API creates carts, adds items and checks out
  cart answers each of its three routes with a fixed or echoed JSON body,
  and asks for no credentials.

  Background:
    Given cart accepts items and checkouts

  @002-outcome-1 @002-outcome-2
  Scenario: Creating a cart returns the same UUIDv7 id each time
    When a client creates a cart
    And a client creates a cart again
    Then each create replied 201 with an id that is a lowercase UUIDv7
    And both creates returned the same id

  @002-outcome-3
  Scenario: Adding an item echoes the SKU and the quantity
    Given a client created a cart
    When a client adds 2 of SKU A to the cart it created
    Then the add replied 201, echoing SKU A and the number 2
    When a client adds 7 of SKU B to the cart it created
    Then the add replied 201, echoing SKU B and the number 7

  @002-outcome-4
  Scenario: Adding an item to a cart id that create never returned echoes it the same way
    Given a client created a cart
    When a client adds 2 of SKU A to a cart id that differs from the created one
    Then the add replied 201, echoing SKU A and the number 2

  @002-outcome-5 @002-outcome-6
  Scenario: Checking out returns the same UUIDv7 purchase id each time, and it is not the cart id
    Given a client created a cart
    When a client checks out the cart it created
    And a client checks out the cart it created again
    Then each checkout replied 202 with a purchase_id that is a lowercase UUIDv7
    And both checkouts returned the same purchase_id
    And the purchase_id differs from the cart id

  @002-outcome-7 @002-outcome-8
  Scenario: Every route replies with JSON, and succeeds without credentials
    When a client with no credentials creates a cart twice, adds two items to it and one to a cart id create never returned, and checks it out twice
    Then every create replied 201, every add 201 and every checkout 202
    And every one of those replies is JSON
