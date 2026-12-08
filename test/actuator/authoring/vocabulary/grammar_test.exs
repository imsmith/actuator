defmodule Actuator.Authoring.Vocabulary.GrammarTest do
  use ExUnit.Case, async: true

  alias Actuator.Authoring.Defaults
  alias Actuator.Authoring.Vocabulary.Grammar

  setup do
    {:ok, g} = Grammar.parse(Defaults.grammar())
    %{g: g}
  end

  test "parses the default grammar and the Home dwell line", %{g: g} do
    assert Grammar.keywords(g) == ~w(WHEN CHANGE DIFFERENCE TIME THING)

    line =
      ~s(WHEN THING "sensor" DIFFERENCE "presence=false" TIME "10 minutes" OBJECT.EDIT THING "light" DIFFERENCE "on" CHANGE "off"   ; after ten minutes)

    {:ok, tree} = Grammar.parse_line(g, line)
    assert Grammar.text(Grammar.find(tree, "time")) == ~s("10 minutes")
    assert Grammar.value(Grammar.find(tree, "time")) == "10 minutes"
    assert [a] = Grammar.all(tree, "action")
    assert Grammar.value(Grammar.find(a, "civ")) == "OBJECT.EDIT"
    assert Grammar.value(Grammar.find(a, "from")) == "on"
    assert Grammar.value(Grammar.find(a, "to")) == "off"
    assert Grammar.find(tree, "held") != nil
    assert Grammar.find(tree, "facets") == nil
  end

  test "a facets token parses and gives its pairs", %{g: g} do
    line =
      ~s(WHEN THING "sensor" CHANGE "presence=true" THING "light" CHANGE "off" [modality=forbidden])

    {:ok, tree} = Grammar.parse_line(g, line)
    assert Grammar.facets(tree) == %{"modality" => "forbidden"}
    assert Grammar.find(tree, "civ") == nil
  end

  test "token spans point back into the line", %{g: g} do
    line = ~s(WHEN THING "sensor" CHANGE "presence=true" THING "light" CHANGE "on")
    {:ok, tree} = Grammar.parse_line(g, line)
    to = Grammar.find(tree, "to")
    {s, e} = Grammar.span(to)
    assert binary_part(line, s, e - s) == ~s("on")
  end

  test "a line missing CHANGE fails with the column and the expectation", %{g: g} do
    assert {:error, {col, msg}} = Grammar.parse_line(g, ~s(WHEN THING "sensor" "x"))
    assert col == 20
    assert msg =~ "CHANGE" and msg =~ "DIFFERENCE"
  end

  test "a bad grammar is an error with its line" do
    assert {:error, {2, _}} = Grammar.parse("a = \"X\" ;\nb = ;")
    assert {:error, {_, msg}} = Grammar.parse("statement = nope ;")
    assert msg =~ "nope"
  end

  test "rename_terminal rewrites only the terminal" do
    out = Grammar.rename_terminal(Defaults.grammar(), "DIFFERENCE", "UNLESS")
    assert out =~ ~s("UNLESS", kv, "TIME")
    refute out =~ "DIFFERENCE"
  end
end
