defmodule Actuator.Authoring.ReverseTest do
  use ExUnit.Case, async: true

  import Actuator.AuthoringHome
  alias Actuator.Authoring.{Defaults, Derive2, Policy, Reverse, Rule}

  setup do
    {ps, []} = Policy.from_lines(lines(), ctx())
    {text, _} = Rule.render(ps, Defaults.code(), ctx())
    doc = Rule.parse(text)
    {cpn, rows} = Derive2.net("home", doc, things(), ctx())
    %{ps: ps, text: text, doc: doc, cpn: cpn, rows: rows}
  end

  defp cmds(doc),
    do:
      for(
        h <- doc.handlers,
        do: {h.event, h.dwell, Enum.map(h.cmds, &{&1.mod, &1.verb, &1.args, &1.conds})}
      )

  test "bindings rows encode in the artifacts format", %{rows: rows} do
    text = Actuator.Artifacts.encode_bindings_rows(rows)
    assert text =~ ~s(prior_light home getLightState observe - 10000 {id light}\n)

    assert text =~
             ~s(setLightState home setLightState tighten getLightState 10000 {id light state {"on"}}\n)
  end

  test "cpn → rule → parse round-trips the handlers and commands", %{
    doc: doc,
    cpn: cpn,
    rows: rows
  } do
    {:ok, rule} = Reverse.cpn_to_rule(cpn, Actuator.Artifacts.encode_bindings_rows(rows), ctx())
    assert Rule.lint(rule) == []
    assert cmds(Rule.parse(rule)) == cmds(doc)
  end

  test "a transition without a bindings row is a lint", %{cpn: cpn} do
    assert {:error, [%{line: _, msg: msg} | _]} = Reverse.cpn_to_rule(cpn, "", ctx())
    assert msg =~ "no bindings row"
  end

  test "rule → vocab gives the three lines back", %{text: text} do
    assert {:ok, lines} = Reverse.rule_to_vocab(text, lines(), ctx())
    assert lines == lines()
  end

  test "rule → vocab reads an edited value and keeps the comments", %{text: text} do
    edited = String.replace(text, ~s(?light "on"]), ~s(?light "off"]), global: false)
    {:ok, lines} = Reverse.rule_to_vocab(edited, lines(), ctx())

    assert hd(lines) ==
             ~s(WHEN THING "sensor" CHANGE "presence=true" OBJECT.EDIT THING "light" DIFFERENCE "off" CHANGE "off"   ; when the presence sensor detects someone is there, turn on the lights.)
  end

  test "editing the inbound path to /t/garage renames the package; a new property declares a field",
       %{ps: ps} do
    spec = Derive2.inbound_spec("home", "/t/home", Derive2.fields(ps, things()), true)
    text = spec |> Derive2.inbound_text() |> String.replace("/t/home", "/t/garage")

    assert {:ok, %{pkg: "garage", path: "/t/garage", new_fields: []}} =
             Reverse.apply_inbound_spec(text, %{pkg: "home", fields: Derive2.fields(ps, things())})

    text2 =
      spec
      |> put_in(["components", "schemas", "trigger", "properties", "zone"], %{
        "type" => "string",
        "format" => "uuid"
      })
      |> Derive2.inbound_text()

    assert {:ok, %{pkg: "home", new_fields: [{"zone", "yang:uuid"}]}} =
             Reverse.apply_inbound_spec(text2, %{
               pkg: "home",
               fields: Derive2.fields(ps, things())
             })

    assert {:error, %{msg: msg}} =
             Reverse.apply_inbound_spec("{not json", %{pkg: "home", fields: []})

    assert msg != ""

    assert {:error, %{msg: m2}} =
             Reverse.apply_inbound_spec(~s({"paths": {"/x": {}}}), %{pkg: "home", fields: []})

    assert m2 =~ "/t/<package-name>"
  end
end
