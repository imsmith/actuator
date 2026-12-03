defmodule Actuator.Scenarios.RunnerTest do
  use ExUnit.Case, async: true

  alias Actuator.Authoring.{Catalog, Session}
  alias Actuator.Scenarios.Gherkin.{Scenario, Step}
  alias Actuator.Scenarios.Runner

  @fixtures Path.expand("../../support/fixtures/catalog", __DIR__)

  @two_lamps """
  # Two lamps

  ```trigger
  device: device-id
  other: device-id
  state: lamp-state
  ```

  ```action first
  fire lamp setState
  snapshot getDevice
  effect tighten
  id: $device
  ```

  ```action second
  fire lamp setState
  snapshot getDevice
  effect tighten
  id: $other
  ```

  ```scenarios
  every-action-fires
  change-refused
  ```
  """

  setup do
    c = Catalog.load(@fixtures)
    %{c: c, p: Session.evaluate(@two_lamps, c)}
  end

  defp run_steps(p, steps) do
    steps =
      Enum.map(steps, fn
        {text, doc} -> step(text, doc)
        text -> step(text, nil)
      end)

    Runner.run(%Scenario{name: "ad hoc", steps: steps}, p)
  end

  defp step(text, doc) do
    [kw, rest] = String.split(text, " ", parts: 2)
    %Step{keyword: kw, text: rest, docstring: doc}
  end

  test "the catalog scenarios pass on the two-lamp document", %{p: p} do
    assert [
             %{status: :passed, name: "Every action fires on the sample detection"},
             %{status: :passed}
           ] = p.scenarios

    assert p.dry_run.passed?
  end

  test "an inline scenario can fail an action and check the reversal", %{c: c} do
    p =
      Session.evaluate(
        @two_lamps <>
          "\n```scenario Second refused\nGiven second answers 409\nWhen the version runs\nThen the run is reversed\nAnd first is set back\nAnd second sends PUT /devices/example-other/state\nAnd the request of first has state on\n```\n",
        c
      )

    assert [%{status: :passed, name: "Second refused"}] =
             Enum.filter(p.scenarios, &(&1.name == "Second refused"))
  end

  test "the relax gate: open by default, closed rejects the run and sets earlier changes back", %{
    c: c
  } do
    relax =
      String.replace(@two_lamps, "effect tighten\nid: $other", "effect relax\nid: $other")

    assert relax != @two_lamps

    p = Session.evaluate(relax, c)

    assert %{status: :passed} =
             run_steps(p, [
               "When the version runs",
               "Then the run is contained",
               "And second fires"
             ])

    assert %{status: :passed} =
             run_steps(p, [
               "Given the relax gate is closed",
               "When the version runs",
               "Then the run is rejected",
               "And second does not fire",
               "And first is set back"
             ])

    assert "Given the relax gate is open|closed" in Runner.vocabulary()
    assert p.dry_run.passed?

    assert %{"gate closed" => %{outcome: :rejected}} =
             Map.take(p.dry_run.previews, ["gate closed"])
  end

  test "detections, positions and declared responses", %{p: p} do
    assert %{status: :passed} =
             run_steps(p, [
               {"Given a detection", ~s({"device": "lamp-9", "other": "lamp-1", "state": "off"})},
               "Given the detection has state on",
               "Given lamp setState answers 503",
               "When the version runs",
               "Then the first action sends PUT /devices/lamp-9/state",
               "Then the run is reversed",
               "Then first is set back",
               "Then the last action does not fire"
             ])
  end

  test "an unknown step, a Then before When, and a non-JSON doc string each fail with a message",
       %{p: p} do
    assert %{status: :failed, message: "no such step: the moon is full"} =
             run_steps(p, ["Given the moon is full"])

    assert %{status: :failed, message: "the version has not run"} =
             run_steps(p, ["Then first fires"])

    assert %{status: :failed, message: "not JSON" <> _} =
             run_steps(p, [{"Given a detection", "{nope"}])
  end

  test "a failing assertion names the step", %{p: p} do
    assert %{status: :failed, failed_step: %Step{text: "second does not fire"}, message: msg} =
             run_steps(p, ["When the version runs", "Then second does not fire"])

    assert msg =~ "second"
  end

  test "an unknown action name is a failure, not a crash", %{p: p} do
    assert %{status: :failed, message: "no action named ghost"} =
             run_steps(p, ["When the version runs", "Then ghost fires"])
  end

  test "the vocabulary lists every pattern" do
    assert Enum.any?(Runner.vocabulary(), &(&1 =~ "When the version runs"))
    assert length(Runner.vocabulary()) >= 12
  end

  test "an assertion before the run never raises, whatever its keyword", %{p: p} do
    for text <- [
          "Given first fires",
          "When the run is succeeded",
          "Given every action fires",
          "Given first is set back"
        ] do
      assert %{status: :failed, message: "the version has not run"} = run_steps(p, [text])
    end
  end

  test "action N answers is an action, and an unknown operation is a failure", %{p: p} do
    assert %{status: :passed} =
             run_steps(p, [
               "Given action 2 answers 409",
               "When the version runs",
               "Then the run is reversed",
               "And first is set back"
             ])

    assert %{status: :failed, message: "no action on lamp nope"} =
             run_steps(p, ["Given lamp nope answers 409"])
  end

  test "every earlier action is set back needs a failed run", %{p: p} do
    assert %{status: :failed, message: "the run did not fail"} =
             run_steps(p, ["When the version runs", "Then every earlier action is set back"])
  end
end
