Feature: Adding to a cart
  A client creates a cart and adds an item to it. On each add, cart resolves
  the SKU with product, and replies 502 when it cannot.

  Background:
    Given product resolves SKUs

  @016-outcome-1 @002-outcome-1 @002-outcome-3 @005-outcome-11
  Scenario: A client creates a cart and adds an item to it
    When a client creates a cart
    Then the create replies 201 with a lowercase UUIDv7 id
    When a client adds an item to that cart
    Then the add replies 201 with the SKU id and the quantity the client sent

  @016-outcome-2 @016-outcome-14
  Scenario Outline: An add replies 502 when cart cannot resolve the SKU, and exposes no token
    Given a cart container of the scenario's own whose call to product <fails>
    When a client adds an item to a cart on that container
    Then the add replies 502 with the error code product_unavailable
    And the add's reply holds neither the token product accepts from cart nor the token the container sent
    And the container's log reports the failed call to product, and does not hold the token it sent

    @005-outcome-12
    Examples: product refuses the token
      | fails                           |
      | carries a token product refuses |

    @005-outcome-13
    Examples: Nothing listens at the product URL
      | fails                                  |
      | goes to a URL at which nothing listens |
