Feature: product resolves a batch of SKUs
  product serves a batch read of SKUs, with the ids as a repeated query
  parameter. It checks the ids and the caller's bearer token, and answers
  with the contract's SkuBatch example whatever ids it was given.

  Background:
    Given product answers requests

  Scenario Outline: product answers a batch within the limit with the SkuBatch example
    When a caller with the dev token asks product to resolve <ids>
    Then the reply has status 200
    And the reply is JSON
    And the reply's body is the SkuBatch example

    @003-outcome-1
    Examples: One id
      | ids                                |
      | one SKU id that the example lacks |

    @003-outcome-2
    Examples: The limit
      | ids                                     |
      | 100 distinct SKU ids the example lacks |

    @003-outcome-4
    Examples: The limit, counted with repeats
      | ids                    |
      | 100 copies of one SKU id |

  Scenario Outline: product refuses a batch it cannot read
    When a caller with the dev token asks product to resolve <ids>
    Then the reply has status 400

    @003-outcome-3
    Examples: Over the limit
      | ids                  |
      | 101 distinct SKU ids |

    @003-outcome-4
    Examples: Over the limit, counted with repeats
      | ids                      |
      | 101 copies of one SKU id |

    @003-outcome-5
    Examples: No ids
      | ids        |
      | no SKU ids |

    @003-outcome-6
    Examples: An id that is not a UUID
      | ids                                            |
      | one SKU id and one value that is not a UUID |

  @003-outcome-7
  Scenario: product asks a caller with no token for a bearer token
    When a caller with no token asks product to resolve one SKU id that the example lacks
    Then the reply has status 401
    And the reply asks for a bearer token

  @003-outcome-8
  Scenario: product refuses a token it is not configured with
    When a caller with a token product is not configured with asks product to resolve one SKU id that the example lacks
    Then the reply has status 401

  @003-outcome-9
  Scenario: product refuses another method on the batch route
    When a caller with the dev token posts to product's batch route
    Then the reply has status 405

  @003-outcome-10
  Scenario: product still lists products
    When a caller with the dev token lists product's products
    Then the reply has status 200
