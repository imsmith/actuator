defmodule Actuator.Authoring.PolicyTest do
  use ExUnit.Case, async: true

  import Actuator.AuthoringHome
  alias Actuator.Authoring.{Defaults, Policy}

  test "three lines give three policies with modalities O O ¬P" do
    {ps, []} = Policy.from_lines(lines(), ctx())
    assert Enum.map(ps, & &1["sym"]) == ["O", "O", "¬P"]
    first = hd(ps)
    assert first["statement"] == "light state=on when sensor presence=true"
    assert first["ref"] == "urn:actuator:home#1"
    assert first["EV"] == "CMD_HOME" and first["MOD"] == "HOME" and first["pkg_id"] == "home"

    assert first["trig"] == %{
             "thing" => "sensor",
             "field" => "presence",
             "value" => "true",
             "kv" => "presence=true",
             "lit" => "true",
             "held" => false,
             "time" => "",
             "dur" => ""
           }

    assert [
             %{
               "thing" => "light",
               "field" => "state",
               "to" => "on",
               "from" => "off",
               "put" => "setLightState",
               "get" => "getLightState",
               "effect" => "tighten",
               "civ" => "OBJECT.EDIT"
             }
           ] = first["acts"]

    assert first["reversible"] and not first["gate"] and first["obligatory"]

    assert first["narrative"] ==
             "when the presence sensor detects someone is there, turn on the lights."

    second = Enum.at(ps, 1)

    assert second["trig"]["dur"] == "10min" and second["trig"]["held"] and
             second["statement"] =~ "held 10 minutes"

    assert Enum.at(ps, 2)["forbidden"]

    assert String.match?(
             first["uuid"],
             ~r/^[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-8[0-9a-f]{3}-[0-9a-f]{12}$/
           )
  end

  test "the policy buffer renders through the template and the records parse back" do
    {ps, _} = Policy.from_lines(lines(), ctx())
    text = Policy.text(ps, Defaults.policy())
    assert text =~ ~s(O "light state=on when sensor presence=true"\t≝ urn:actuator:home#1)
    assert text =~ "HOME::setLightState light \"on\" · tighten"
    assert {:ok, [p1, _, p3]} = ExCommonrule.parse_all(Policy.records(ps))
    assert p1.scope == "actuator.home" and p3.modality == :forbidden

    assert "civ:OBJECT.EDIT" in p1.justified_by and
             "spec:put /lights/{id}/state" in p1.justified_by
  end

  test "an unknown thing is a lint, not a policy" do
    {ps, [%{line: 1, msg: msg}]} =
      Policy.from_lines([~s(WHEN THING "toaster" CHANGE "x=1" THING "light" CHANGE "on")], ctx())

    assert ps == [] and msg =~ "toaster"
  end

  test "a bad enum value and a line that does not parse are lints with their line" do
    {ps, lints} =
      Policy.from_lines(
        [
          ~s(WHEN THING "sensor" CHANGE "presence=true" THING "light" CHANGE "purple"),
          "WHEN nonsense"
        ],
        ctx()
      )

    assert ps == []
    assert [%{line: 1, msg: m1}, %{line: 2, msg: m2}] = lints
    assert m1 =~ "state ∈ {on, off}" and m2 =~ "expected"
  end
end
