Feature: Adding to a cart
  A user has one cart, and the user's first add creates it. On each add, cart
  resolves the SKU with product, and stores the line, with the SKU's shop,
  only when the SKU resolves. An add of an SKU the cart holds adds to its quantity. cart
  replies 422 for an SKU that product does not know, and 502 when it cannot
  resolve the SKU.

  Background:
    Given product resolves SKUs

  @019-outcome-1 @019-outcome-2
  Scenario: A user's first add creates the cart, holding that one line
    Given user Ada has no cart
    When a client adds 2 of shop A's SKU to user Ada's cart
    Then the add replies 201 with shop A's SKU id, its shop id and the quantity 2
    When a client adds 1 of shop A's SKU to user Ada's cart
    Then the add replies 201 with shop A's SKU id, its shop id and the quantity 3
    When a client adds 4 of shop B's SKU to user Ada's cart
    Then the add replies 201 with shop B's SKU id, its shop id and the quantity 4

  @019-outcome-1 @019-outcome-3
  Scenario: An add of an SKU the cart already holds replies with the sum
    Given user Ada's cart holds 2 of shop A's SKU
    When a client adds 3 of shop A's SKU to user Ada's cart
    Then the add replies 201 with shop A's SKU id, its shop id and the quantity 5

  @019-outcome-4
  Scenario: An add for one user changes no other user's cart
    Given user Ada's cart holds 2 of shop A's SKU
    And user Bob's cart holds 10 of shop A's SKU
    And user Cy has no cart
    When a client adds 3 of shop A's SKU to user Ada's cart
    Then the add replies 201 with shop A's SKU id, its shop id and the quantity 5
    When a client adds 1 of shop A's SKU to user Bob's cart
    Then the add replies 201 with shop A's SKU id, its shop id and the quantity 11
    When a client adds 1 of shop A's SKU to user Cy's cart
    Then the add replies 201 with shop A's SKU id, its shop id and the quantity 1

  @019-outcome-6
  Scenario: An add of an SKU that product does not know replies 422, and leaves the cart unchanged
    Given user Ada's cart holds 2 of shop A's SKU
    When a client adds 1 of the SkuBatch example's missing SKU to user Ada's cart
    Then the add replies 422 with the error code unknown_sku
    When a client adds 1 of shop A's SKU to user Ada's cart
    Then the add replies 201 with shop A's SKU id, its shop id and the quantity 3

  @016-outcome-2 @016-outcome-14 @019-outcome-11
  Scenario Outline: An add replies 502 when cart cannot resolve the SKU, and exposes no token
    Given a cart container of the scenario's own whose call to product <fails>
    When a client adds an item to a user's cart on that container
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
