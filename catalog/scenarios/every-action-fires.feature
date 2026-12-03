Feature: Every action fires

  Scenario: Every action fires on the sample detection
    When the version runs
    Then every action fires
    And the run is contained
