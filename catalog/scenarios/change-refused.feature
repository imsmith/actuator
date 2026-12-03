Feature: A refused change is set back

  Scenario: A later change is refused and the network is put back
    Given the last action answers 409
    When the version runs
    Then the run is reversed
    And every earlier action is set back
