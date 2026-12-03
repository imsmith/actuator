defmodule Actuator.Authoring.DocumentTest do
  use ExUnit.Case, async: true
  alias Actuator.Authoring.Document

  @lights """
  # Lights

  When the SOC says a lamp should change, set it.

  ```trigger
  device: device-id
  state: lamp-state
  ```

  ```term lamp-state
  type enumeration { enum on; enum off; }
  ```

  ```action set
  fire lamp setState
  id: $device
  ```
  """

  test "parses name, prose, trigger, terms and actions" do
    d = Document.parse(@lights)
    assert d.name == "Lights"
    assert String.starts_with?(d.prose, "When the SOC")
    assert d.trigger == [{"device", "device-id"}, {"state", "lamp-state"}]
    assert d.terms["lamp-state"] == "type enumeration { enum on; enum off; }"

    assert [
             %Document.Action{
               name: "set",
               source: {:fire, "lamp", "setState"},
               slots: %{"id" => "device"}
             }
           ] =
             d.actions

    assert d.problems == []
  end

  test "an unterminated fence keeps the known blocks and names the line" do
    d = Document.parse(@lights <> "\n```action more\nfire lamp getDevice\n")
    assert length(d.actions) == 1
    assert {19, "fence opened at line 19 is not closed"} in d.problems
  end

  test "an unknown block kind is a problem, not a crash" do
    d = Document.parse("# X\n\n```yaml\na: 1\n```\n")

    assert [{3, "block kind yaml is not trigger, term, action, scenario or scenarios"}] =
             d.problems
  end

  test "a second trigger block is reported and the first stands" do
    d = Document.parse(@lights <> "\n```trigger\nother: device-id\n```\n")
    assert d.trigger == [{"device", "device-id"}, {"state", "lamp-state"}]

    assert Enum.any?(d.problems, fn {_, m} ->
             m == "a second trigger block; the first one stands"
           end)
  end

  test "an action without a fire or use line is a problem" do
    d = Document.parse("# X\n\n```action bad\nid: $device\n```\n")
    assert Enum.any?(d.problems, fn {_, m} -> m =~ "action bad needs a first line" end)
  end

  test "a use line is parsed" do
    d = Document.parse("# X\n\n```action set\nuse lamp-set-state\n```\n")
    assert [%Document.Action{source: {:use, "lamp-set-state"}}] = d.actions
  end

  test "an unterminated fence followed by another block names the first fence and keeps the block" do
    d =
      Document.parse(
        "# X\n\n```trigger\ndevice: device-id\n\n```action a\nfire lamp getDevice\n```\n"
      )

    assert {3, "fence opened at line 3 is not closed"} in d.problems
    assert [%Document.Action{name: "a"}] = d.actions
  end

  test "snapshot and effect lines are parsed into the action" do
    d =
      Document.parse(
        "# X\n\n```action set\nfire lamp setState\nsnapshot getDevice\neffect tighten\nid: $device\n```\n"
      )

    assert [
             %Document.Action{
               snapshot: "getDevice",
               effect: "tighten",
               slots: %{"id" => "device"}
             }
           ] = d.actions
  end

  test "an action without those lines observes and has no snapshot" do
    d = Document.parse("# X\n\n```action get\nfire lamp getDevice\nid: $device\n```\n")
    assert [%Document.Action{snapshot: nil, effect: "observe"}] = d.actions
  end

  test "scenario blocks and a scenarios list are read" do
    doc =
      Document.parse(
        "# X\n\n```scenario Refused\nGiven second answers 409\nWhen the version runs\n```\n\n```scenarios\nevery-action-fires\nchange-refused\n```\n"
      )

    assert [%{name: "Refused", body: body, line: 3}] = doc.scenarios
    assert body =~ "Given second answers 409"
    assert doc.scenario_refs == ["every-action-fires", "change-refused"]
    assert doc.problems == []
  end
end
