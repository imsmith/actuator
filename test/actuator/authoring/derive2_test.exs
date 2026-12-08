defmodule Actuator.Authoring.Derive2Test do
  use ExUnit.Case, async: true

  import Actuator.AuthoringHome
  alias Actuator.Authoring.{Defaults, Derive2, Policy, Rule}

  setup do
    {ps, []} = Policy.from_lines(lines(), ctx())
    {text, _} = Rule.render(ps, Defaults.code(), ctx())
    %{ps: ps, doc: Rule.parse(text)}
  end

  test "fields: the trigger things, the trigger field, the acted-on things", %{ps: ps} do
    assert [
             %{name: "sensor", mandatory: true, type: "string"},
             %{name: "presence", mandatory: false, type: "boolean"},
             %{name: "light", mandatory: true}
           ] =
             Derive2.fields(ps, things())
  end

  test "the yang parses and names the listener payload", %{ps: ps} do
    y = Derive2.yang("home", ps, things(), [%{name: "avx-common", prefix: "avx"}])
    assert {:ok, _} = ExYang.parse(y)
    assert y =~ ~s(description "Payload of the home listener.")
    assert y =~ ~s(reference "urn:actuator:home#1 urn:actuator:home#2 urn:actuator:home#3")
    assert y =~ "import avx-common { prefix avx; }"
    assert y =~ "leaf presence { type boolean; }"
    assert y =~ "leaf sensor { type string; mandatory true; }"
  end

  test "the Home net is one net with one inbox and three guarded handlers", %{doc: doc} do
    {cpn, rows} = Derive2.net("home", doc, things(), ctx())
    {:ok, net} = ExCpn.parse(cpn)
    assert {:ok, _} = ExCpn.validate(net)
    assert Enum.count(net.places, &(&1.name == "inbox")) == 1
    assert Enum.count(net.places, &(&1.name == "done")) == 1
    names = Enum.map(net.transitions, & &1.name)

    assert "prior_light" in names and "setLightState" in names and "prior_light-2" in names and
             "refuse-3" in names

    assert Enum.find(net.transitions, &(&1.name == "prior_light")).guard.expr ==
             "$r(presence) eq true"

    assert Enum.find(net.transitions, &(&1.name == "setLightState")).guard.expr ==
             "$r(presence) eq true"

    assert cpn =~ "  # if $prior_light eq \"off\"\n"

    assert cpn =~ "yang import home"

    assert [
             %{
               transition: "prior_light",
               spec: "home",
               operation_id: "getLightState",
               effect: "observe",
               slots: %{"id" => "light"}
             }
             | _
           ] = rows

    assert %{
             operation_id: "setLightState",
             effect: "tighten",
             snapshot_operation_id: "getLightState",
             timeout_ms: 10_000,
             slots: %{"id" => "light", "state" => "\"on\""}
           } =
             Enum.find(rows, &(&1.transition == "setLightState"))

    assert length(rows) == 4
  end

  test "the inbound spec names the package path and the trigger fields", %{ps: ps} do
    spec = Derive2.inbound_spec("home", "/t/home", Derive2.fields(ps, things()), true)

    assert %{
             "paths" => %{
               "/t/home" => %{"post" => %{"x-anemos-event" => "CMD_HOME"}},
               "/t/home/revert" => _
             }
           } = spec

    assert spec["components"]["schemas"]["trigger"]["required"] == ["sensor", "light"]

    assert spec["components"]["schemas"]["trigger"]["properties"]["presence"] == %{
             "type" => "boolean",
             "x-yang" => "home:trigger/presence"
           }

    assert Derive2.inbound_text(spec) =~ "\"/t/home\""
  end

  test "outbound requests, one per command", %{doc: doc} do
    out = Derive2.outbound(doc, things(), ctx())

    assert Enum.map(out, & &1.step) == [
             "prior_light",
             "setLightState",
             "prior_light-2",
             "setLightState-2"
           ]

    assert Enum.at(out, 1).request == "put /lights/‹light›/state\n  {\"state\":\"on\"}"
    assert Enum.at(out, 1).effect == "tighten" and Enum.at(out, 0).effect == "observe"
  end
end
