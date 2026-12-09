Feature: cart calls product when an item is added
  On each add, cart asks product to resolve the SKU with its bearer token. It
  echoes the item when product answers, and replies 502 when the call fails.

  @005-outcome-11
  Scenario: With the stack up, an add echoes the item
    Given cart accepts items
    When a client adds 2 of SKU A to the fixed cart
    Then the add replied 201, echoing SKU A and the number 2

  Scenario Outline: An add replies 502 when cart's call to product fails
    Given a cart container on the stack's network, with <product setting>
    When a client adds 2 of SKU A to the fixed cart on that container
    Then the add replied 502 with the error code product_unavailable
    And the add's reply holds neither the token product accepts from cart nor the container's token

    @005-outcome-12
    Examples: A token product refuses
      | product setting                  |
      | a token product does not accept |

    @005-outcome-13
    Examples: No product to call
      | product setting                                                      |
      | the token product accepts and a product URL at which nothing listens |

  @005-outcome-14
  Scenario: cart starts and passes its healthcheck while product is out of reach
    Given a cart container on no network that reaches product
    Then the container passes cart's healthcheck within 60 seconds
    And the container cannot reach product
