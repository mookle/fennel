Feature: Each checkout runs its own Compose project
  compose.yaml names no project, so Compose names it after the checkout's
  folder, and each published host port follows a variable.

  Scenario Outline: Compose names the project after the folder that holds compose.yaml
    Then compose.yaml sets no top-level name
    And a copy of compose.yaml in a folder named <folder> makes a project named <folder>
    And the tree's project takes the name of the tree's folder

    @013-outcome-1
    Examples:
      | folder                 |
      | fennel                 |
      | 013-worktree-isolation |

  @013-outcome-2
  Scenario: With the port variables unset, each service publishes its default host port on loopback
    Then with every port variable unset, each service publishes its container port on loopback at its default host port

  @013-outcome-3
  Scenario: With each port variable set to a number, its service publishes on that number
    Then with each port variable set to a number of its own, its service publishes its container port on loopback at that number

  @013-outcome-4
  Scenario: With the port variables empty, Docker picks each host port
    Then with every port variable empty, each service publishes its container port on loopback, at a host port Docker picks
    And the stack publishes the container port of every service on loopback

  @013-outcome-5
  Scenario: No service of the stack publishes beyond loopback, or a port it should not
    Then every service in the run's configuration publishes its container port on loopback, and no other port
    And every container of the stack publishes its container port on loopback, and no other port
