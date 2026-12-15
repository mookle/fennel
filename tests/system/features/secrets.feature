Feature: Secrets
  No service exposes a secret when a call fails. The scenarios of the other
  features check the failures they produce. These are the failures no other
  scenario produces.

  @016-outcome-14
  Scenario Outline: <service> keeps a broker password the broker refuses out of its log
    Given a <service> container of the scenario's own whose broker password the broker refuses
    Then the container's log reports that it cannot connect to the broker, and does not hold its broker password

    @010-outcome-19
    Examples: order
      | service |
      | order   |

    @011-outcome-10
    Examples: product
      | service |
      | product |
