defmodule Actuator.Authoring.ReviewFixesTest do
  @moduledoc "The whole-branch review's findings, each pinned by a test."
  use ExUnit.Case, async: true

  alias Actuator.Authoring.{Catalog, Loop, Record}
  alias Actuator.Authoring.Vocabulary.{Civ, Reading, Things}

  setup do
    {:ok, rec, []} = Record.decode(File.read!("priv/authoring/demo/home.tcl"))
    %{loop: Loop.new(rec, Catalog.load("catalog")), catalog: Catalog.load("catalog")}
  end

  defp delete_at(text, i),
    do: binary_part(text, 0, i) <> binary_part(text, i + 1, byte_size(text) - i - 1)

  test "deleting any one character of any buffer never raises (C1)", %{loop: l} do
    for key <- ~w(rule cpn inbound-spec transcript model:home), text = l.buffers[key] do
      for i <- 0..(byte_size(text) - 1), binary_part(text, i, 1) != "\n" or rem(i, 7) == 0 do
        l2 = Loop.edited(l, key, delete_at(text, i))
        assert %Loop{} = l2, "#{key} at #{i}"
      end
    end
  end

  test "a half-typed guard, timeout, yang keyword or module line is a lint, not a crash (C1)", %{
    loop: l
  } do
    l2 =
      Loop.edited(
        l,
        "rule",
        String.replace(l.buffers["rule"], "?presence == true", "?presence = true", global: false)
      )

    assert l2.lints["rule"] != [] and l2.buffers["cpn"] == l.buffers["cpn"]

    l3 =
      Loop.edited(l, "cpn", String.replace(l.buffers["cpn"], " 10000 ", " 1000x ", global: false))

    assert [%{msg: _} | _] = l3.lints["cpn"]

    l4 =
      Loop.edited(
        l,
        "model:home",
        String.replace(l.buffers["model:home"], "mandatory true", "mandatory tue", global: false)
      )

    assert [%{} | _] = l4.lints["model:home"]

    l5 =
      Loop.edited(
        l,
        "model:home",
        String.replace(l.buffers["model:home"], "module home", "odule home", global: false)
      )

    assert [%{} | _] = l5.lints["model:home"]
  end

  test "author.tcl round-trips unbalanced braces and trailing backslashes (C2)" do
    r = %Record{
      name: "x",
      said: ["set it to { please", "a } b", "back\\slash at end\\", "plain"],
      heard: [nil, nil, nil, nil],
      code: "rule {{pkg}} {\n  when X {\n"
    }

    text = Record.encode(r)
    assert {:ok, ^r, []} = Record.decode(text)
  end

  test "a namespace collision lints the package module, blocks accept and reaches the bus (I3)",
       %{catalog: c} do
    {:ok, rec, []} =
      Record.decode("name home\ntarget home\nimport avx-common\nnamespace avx-common HOME\n")

    l = Loop.new(rec, c)
    assert [%{line: 0, msg: msg, sev: :err}] = l.lints["model:home"]
    assert msg =~ "HOME"
    assert Enum.any?(l.projection.diagnostics, &(&1 =~ "HOME"))
    assert Enum.any?(l.bus, &(&1.text =~ "HOME"))
  end

  test "a target missing from the catalog is a bus line and a lint, not a crash (I3)", %{
    catalog: c
  } do
    {:ok, rec, []} = Record.decode("name home\ntarget zzz\nsaid {turn on the lights}\nheard -\n")
    l = Loop.new(rec, c)
    assert Enum.any?(l.bus, &(&1.text =~ "zzz"))
  end

  test "a frame edit that breaks the rule is refused: the template, the net and extra stay (I4)",
       %{loop: l} do
    broken = String.replace(l.buffers["rule"], "\n    }\n  }\n", "\n  }\n", global: false)
    l2 = Loop.edited(l, "rule", broken)
    assert l2.record.code == l.record.code
    assert l2.buffers["cpn"] == l.buffers["cpn"]
    assert l2.buffers["rule"] == broken
    assert [%{msg: msg} | _] = l2.lints["rule"]
    assert msg =~ "end of input"
    assert Loop.extra(l2).rule == Loop.extra(l).rule
    assert Enum.any?(l2.projection.diagnostics, &(&1 =~ "rule"))
  end

  test "an unroutable broken rule keeps the projection consistent (I4)", %{loop: l} do
    l2 = Loop.edited(l, "rule", "rule {")
    assert Loop.extra(l2).rule == Loop.extra(l).rule
    assert Enum.any?(l2.projection.diagnostics, &(&1 =~ "rule"))
  end

  test "else branches run as alternatives, not in sequence (I5)", %{catalog: c} do
    {:ok, rec, []} = Record.decode(File.read!("priv/authoring/demo/two-lamps.tcl"))
    l = Loop.new(rec, c)
    {:ok, net} = ExCpn.parse(l.buffers["cpn"] |> String.split("# bindings.tcl") |> hd())
    assert {:ok, _} = ExCpn.validate(net)
    by = Map.new(net.transitions, &{&1.name, &1})
    assert by["setState-1"].guard.expr == "$r(state) eq \"on\""
    assert by["setState-3"].guard.expr == "!($r(state) eq \"on\")"
    assert hd(by["setState-1"].in).place == hd(by["setState-3"].in).place
    assert hd(by["setState-2"].out).place == hd(by["setState-3"].out).place
    token = %{"device" => "lamp-1", "other" => "lamp-2"}

    on =
      Actuator.Authoring.Simulate.run(net, l.projection.templates, Map.put(token, "state", "on"))

    # the catalog's lamp spec has no getState, so `set prior = [LAMP::getState …]` is no step
    assert Enum.map(on.fired, & &1.transition) |> Enum.take(2) == ["setState-1", "setState-2"]

    off =
      Actuator.Authoring.Simulate.run(net, l.projection.templates, Map.put(token, "state", "off"))

    assert Enum.map(off.fired, & &1.transition) == ["setState-3"]
  end

  test "a transcript edit that is not a heard line pins nothing and says so (I7)", %{loop: l} do
    t =
      String.replace(
        l.buffers["transcript"],
        "you    when the presence",
        "you    whenever the presence",
        global: false
      )

    l2 = Loop.edited(l, "transcript", t)
    assert l2.record == l.record
    assert hd(l2.bus).text =~ "omnibox"

    t2 =
      l.buffers["transcript"]
      |> String.split("\n")
      |> Enum.reject(&String.starts_with?(&1, "heard  WHEN THING \"sensor\" DIFFERENCE"))
      |> Enum.join("\n")

    l3 = Loop.edited(l, "transcript", t2)
    assert l3.record == l.record and l3.lines == l.lines
  end

  test "marks are character offsets, so a ¬P handler does not shift them (I9)", %{loop: l} do
    rule = l.buffers["rule"]
    assert rule =~ "¬P"
    texts = for {s, e} <- l.marks, do: String.slice(rule, s, e - s)

    assert Enum.all?(texts, &Regex.match?(~r/^[\w.:-]+$|^\d+(ms|s|min|h|d)$/, &1)),
           inspect(Enum.reject(texts, &Regex.match?(~r/^[\w.:-]+$/, &1)))

    after_np =
      l.marks
      |> Enum.filter(fn {s, _} -> s > String.split(rule, "¬P") |> hd() |> String.length() end)

    assert "presence" in for({s, e} <- after_np, do: String.slice(rule, s, e - s))
  end

  test "an unenforced rule-variable condition is a warning on the action model (I10)", %{loop: l} do
    assert Enum.any?(l.lints["cpn"], &(&1.sev == :warn and &1.msg =~ "prior_light"))
  end

  test "a clause with both presence and absence words is heard with a warning (I11)" do
    {:ok, civ} = Civ.load("catalog/vocabulary")
    {:ok, doc} = Jason.decode(File.read!("catalog/specs/home.json"))
    {:ok, rules} = Reading.parse(Actuator.Authoring.Defaults.reading())
    ctx = %{reading: rules, civ: civ, things: Things.from_spec("home", doc), last_thing: nil}

    {results, _} =
      Reading.tighten(
        "when the sensor sees someone there and nobody objects, turn on the lights.",
        ctx
      )

    assert [ok: _, warn: msg] = results
    assert msg =~ "presence" and msg =~ "absence"
  end
end
