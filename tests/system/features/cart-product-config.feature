Feature: cart holds product's URL and a token product accepts
  compose.yaml gives cart a bearer token that product accepts and the URL of
  product. cart reads both into its application config at start, and refuses
  to start without either of them.

  @004-outcome-1
  Scenario: compose.yaml gives cart the token it gives product for cart
    Then the configuration gives product a non-empty cart token, and gives cart the same token

  @004-outcome-2
  Scenario: compose.yaml gives cart product's URL on the stack's network
    Then the configuration gives cart the product URL on the stack's network

  @004-outcome-3
  Scenario: The token has one source in compose.yaml
    Then the cart token's value appears exactly once in compose.yaml

  @004-outcome-4
  Scenario: Neither product nor cart waits for the other
    Then neither product nor cart depends on the other

  @004-outcome-5
  Scenario: product accepts the token compose.yaml gives cart
    Then product answers a request with the configured cart token with 200, within 90 seconds

  Scenario Outline: cart holds the value compose.yaml gives it in its running application config
    Then cart's running application config holds <key> as <value>

    @004-outcome-6
    Examples: The URL
      | key         | value                                  |
      | product_url | the product URL on the stack's network |

    @004-outcome-7
    Examples: The token
      | key           | value                     |
      | product_token | the configured cart token |

  @004-outcome-12
  Scenario: The configured token is more than whitespace
    Then the configured cart token holds more than whitespace

  Scenario Outline: cart refuses to start without its product URL or token
    When the cart image runs for up to 30 seconds with <variable> <state>, and the other variables it needs set
    Then it exited non-zero, and its output names <variable>

    @004-outcome-8
    Examples: The token unset
      | variable                  | state |
      | FENNEL_CART_PRODUCT_TOKEN | unset |

    @004-outcome-9
    Examples: The token empty
      | variable                  | state |
      | FENNEL_CART_PRODUCT_TOKEN | empty |

    @004-outcome-10
    Examples: The URL unset
      | variable                | state |
      | FENNEL_CART_PRODUCT_URL | unset |

    @004-outcome-11
    Examples: The URL empty
      | variable                | state |
      | FENNEL_CART_PRODUCT_URL | empty |

    @004-outcome-12
    Examples: Only whitespace counts as empty
      | variable                  | state          |
      | FENNEL_CART_PRODUCT_TOKEN | one space      |
      | FENNEL_CART_PRODUCT_TOKEN | several spaces |
      | FENNEL_CART_PRODUCT_URL   | one space      |
      | FENNEL_CART_PRODUCT_URL   | several spaces |
