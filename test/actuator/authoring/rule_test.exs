defmodule Actuator.Authoring.RuleTest do
  use ExUnit.Case, async: true

  import Actuator.AuthoringHome
  alias Actuator.Authoring.{Defaults, Policy, Rule}

  defp home_rule do
    {ps, []} = Policy.from_lines(lines(), ctx())
    Rule.render(ps, Defaults.code(), ctx())
  end

  test "the Home rule renders, parses as Anemos, and has three handlers plus a revert" do
    {text, segs} = home_rule()
    assert Rule.lint(text) == []
    assert %{name: "home", context: "actuator.home", handlers: hs} = Rule.parse(text)
    assert length(hs) == 4
    assert Enum.map(hs, & &1.event) == ["CMD_HOME", "CMD_HOME", "CMD_HOME", "CMD_HOME_REVERT"]
    assert Enum.at(hs, 1).dwell == "10min"
    assert Enum.at(hs, 0).note == "O urn:actuator:home#1"

    assert [
             %{mod: "HOME", verb: "getLightState", args: ["?light"], bind: "prior_light"},
             %{verb: "setLightState", args: ["?light", "\"on\""]}
           ] =
             Enum.at(hs, 0).cmds

    assert hd(Enum.at(hs, 0).conds) == "?presence == true"

    assert Enum.at(Enum.at(hs, 0).cmds, 1).conds == [
             "?presence == true",
             "$prior_light == \"off\""
           ]

    assert Enum.at(hs, 2).cmds == [] and Enum.at(hs, 2).forbidden
    assert Enum.any?(segs, &(&1.kind == :val and &1.path == "policies.0.acts.0.to"))
    assert text =~ "if $prior_light == \"off\" {"
  end

  test "a broken rule is one lint with the parser's line" do
    assert [%{line: 1, msg: msg}] = Rule.lint("rule {")
    assert msg =~ "rule name"
    assert [%{line: 3}] = Rule.lint("rule x {\n  when CMD_X {\n    bogus here\n  }\n}\n")
  end

  test "parse tolerates text the parser rejects and keeps what it can read" do
    doc =
      Rule.parse(
        "rule x {\n  context actuator.x\n  when CMD_X {\n    [A::b ?c]\n  bogus\n  }\n}\n"
      )

    assert [%{event: "CMD_X", cmds: [%{mod: "A", verb: "b"}]}] = doc.handlers
  end
end
