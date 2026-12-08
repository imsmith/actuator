defmodule Actuator.Authoring.LoopTest do
  use ExUnit.Case, async: true

  alias Actuator.Authoring.{Catalog, Loop, Record}

  setup do
    {:ok, rec, []} = Record.decode(File.read!("priv/authoring/demo/home.tcl"))
    %{loop: Loop.new(rec, Catalog.load("catalog"))}
  end

  test "home derives three policies, a rule, a module, one net, the spec and a passing dry run",
       %{loop: l} do
    assert length(l.policies) == 3
    assert l.lints["rule"] == [] and l.lints["transcript"] == []
    assert l.buffers["model:home"] =~ "module home"
    assert l.buffers["model:avx-common"] =~ "module avx-common"
    assert l.buffers["inbound-spec"] =~ "\"/t/home\""
    assert l.buffers["cpn"] =~ "yang import home" and l.buffers["cpn"] =~ "# bindings.tcl"
    assert l.buffers["policy"] =~ "≝ urn:actuator:home#1"
    assert l.buffers["outbound"] =~ "put /lights/‹light›/state"
    assert l.buffers["transcript"] =~ "heard  WHEN THING \"sensor\""
    assert l.marks != []
    assert l.projection.dry_run.passed?
    assert Enum.map(l.projection.scenarios, & &1.status) == [:passed, :passed, :passed]
    assert l.projection.diagnostics == []
  end

  test "an info edit on the rule rewrites the statement everywhere", %{loop: l} do
    l2 =
      Loop.edited(
        l,
        "rule",
        String.replace(l.buffers["rule"], ~s(?light "on"]), ~s(?light "off"]), global: false)
      )

    assert hd(l2.lines) =~ ~s(DIFFERENCE "off" CHANGE "off")
    assert hd(l2.policies)["statement"] =~ "state=off"
    assert l2.buffers["cpn"] =~ ~s(state {"off"})
    assert hd(l2.record.heard) =~ ~s(CHANGE "off")
    assert [%{} | _] = l2.bus
  end

  test "a frame edit updates the hidden template and every handler", %{loop: l} do
    l2 =
      Loop.edited(
        l,
        "rule",
        String.replace(l.buffers["rule"], "set prior_light", "set was_light", global: false)
      )

    assert l2.record.code =~ "set was_{{thing}}"
    assert length(Regex.scan(~r/set was_light/, l2.buffers["rule"])) == 2
  end

  test "a keyword edit in a heard line renames the grammar", %{loop: l} do
    t = String.replace(l.buffers["transcript"], "DIFFERENCE", "UNLESS", global: false)
    l2 = Loop.edited(l, "transcript", t)
    assert l2.record.grammar =~ ~s("UNLESS")
    assert l2.record.reading =~ "UNLESS"
    assert Enum.all?(l2.lines, &(not String.contains?(&1, "DIFFERENCE")))
    assert l2.lints["rule"] == [] and length(l2.policies) == 3
  end

  test "a value edit in a heard line pins the line", %{loop: l} do
    t =
      String.replace(l.buffers["transcript"], ~s(TIME "10 minutes"), ~s(TIME "5 minutes"),
        global: false
      )

    l2 = Loop.edited(l, "transcript", t)
    assert Enum.at(l2.record.heard, 1) =~ ~s(TIME "5 minutes")
    assert l2.buffers["rule"] =~ "for 5min"
  end

  test "a broken rule keeps the previous projection and lints", %{loop: l} do
    l2 = Loop.edited(l, "rule", "rule {")
    assert [%{line: 1}] = l2.lints["rule"]
    assert l2.buffers["cpn"] == l.buffers["cpn"]
    assert l2.buffers["rule"] == "rule {"
  end

  test "a cpn edit speaks back to the rule and the vocabulary", %{loop: l} do
    t = String.replace(l.buffers["cpn"], ~s(state {"on"}), ~s(state {"off"}), global: false)
    l2 = Loop.edited(l, "cpn", t)
    assert hd(l2.lines) =~ ~s(CHANGE "off")
    assert Enum.all?(l2.lints["cpn"], &(&1.sev == :warn))
  end

  test "an inbound spec edit renames the package and declares a field", %{loop: l} do
    t =
      l.buffers["inbound-spec"]
      |> Jason.decode!()
      |> put_in(["components", "schemas", "trigger", "properties", "zone"], %{
        "type" => "string",
        "format" => "uuid"
      })
      |> Jason.encode!(pretty: true)
      |> String.replace("/t/home", "/t/garage")

    l2 = Loop.edited(l, "inbound-spec", t)
    assert l2.record.name == "garage" and l2.record.inbound == "/t/garage"
    assert l2.buffers["cpn"] =~ "yang import garage"
    assert l2.buffers["model:garage"] =~ "leaf zone { type yang:uuid; }"
    assert l2.buffers["model:garage"] =~ "import ietf-yang-types"
  end

  test "saying adds a heard line; an unreadable sentence is a hint on the bus", %{loop: l} do
    l2 = Loop.say(l, "fly me to the moon")
    assert length(l2.record.said) == 4 and length(l2.lines) == 3
    assert hd(l2.bus).text =~ "could not read"
  end

  test "two-lamps starts from a rule and reads the vocabulary back" do
    {:ok, rec, []} = Record.decode(File.read!("priv/authoring/demo/two-lamps.tcl"))
    l = Loop.new(rec, Catalog.load("catalog"))
    assert l.buffers["rule"] == rec.rule
    assert [line] = l.lines
    assert line =~ ~s(WHEN THING "device" CHANGE "state=on")
    assert l.buffers["model:two-lamps"] =~ "module two-lamps"
  end

  test "extra carries the record, the policies and the rule", %{loop: l} do
    %{author_record: r, policies: p, rule: rule} = Loop.extra(l)
    assert r =~ "name home" and p =~ "urn:actuator:home#1" and rule =~ "rule home"
  end
end
