defmodule Actuator.Scenarios.GherkinTest do
  use ExUnit.Case, async: true

  alias Actuator.Scenarios.Gherkin
  alias Actuator.Scenarios.Gherkin.{Feature, Scenario, Step}

  test "parses features with doc strings, tables, And/But and tags" do
    {:ok, f} =
      Gherkin.parse("""
      @smoke
      Feature: Lamps
        # a comment
        Scenario: On
          Given a detection
            \"\"\"
            {"device": "lamp-1"}
            \"\"\"
          When the version runs
          Then action first fires
          And action second fires
          But the run is not reversed
        Scenario: Table
          Given lamp setState answers 409
            | code | 409 |
      """)

    assert %Feature{name: "Lamps", tags: ["smoke"]} = f
    [%Scenario{name: "On", steps: on}, %Scenario{name: "Table", steps: table}] = f.scenarios

    assert [
             %Step{keyword: "Given", text: "a detection", docstring: ~s({"device": "lamp-1"})},
             %Step{keyword: "When", text: "the version runs"},
             %Step{keyword: "Then", text: "action first fires"},
             %Step{keyword: "Then", text: "action second fires"},
             %Step{keyword: "Then", text: "the run is not reversed"}
           ] = on

    assert [%Step{keyword: "Given", table: [["code", "409"]]}] = table
  end

  test "a step before a scenario and a missing Feature line are errors" do
    assert {:error, {1, _}} = Gherkin.parse("Scenario: x\n")
    assert {:error, {2, _}} = Gherkin.parse("Feature: f\n  Given x\n")
  end

  test "encode is the inverse of parse" do
    {:ok, f} =
      Gherkin.parse(
        "Feature: F\n  Scenario: S\n    Given a\n      \"\"\"\n      {\"x\": 1}\n      \"\"\"\n    When b\n    Then c\n"
      )

    text = Gherkin.encode("F", f.scenarios)
    assert {:ok, again} = Gherkin.parse(text)
    assert strip_lines(again) == strip_lines(f)
  end

  defp strip_lines(%Feature{scenarios: ss} = f) do
    %{
      f
      | scenarios:
          Enum.map(ss, fn s -> %{s | line: 0, steps: Enum.map(s.steps, &%{&1 | line: 0})} end)
    }
  end
end
