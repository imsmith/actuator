defmodule Actuator.Authoring.MustacheTest do
  use ExUnit.Case, async: true

  alias Actuator.Authoring.Mustache

  test "sections, inverted sections, dotted paths, standalone lines" do
    t = "a\n{{#xs}}\n- {{n}}\n{{/xs}}\n{{^xs}}none{{/xs}}z {{p.q}}"

    assert Mustache.render(t, %{"xs" => [%{"n" => 1}, %{"n" => 2}], "p" => %{"q" => "Q"}}) ==
             "a\n- 1\n- 2\nz Q"

    assert Mustache.render(t, %{"xs" => [], "p" => %{"q" => "Q"}}) == "a\nnonez Q"
  end

  test "an object section pushes a frame, a truthy scalar does not, {{.}} is the item, length works" do
    t = "{{#p}}{{q}}{{/p}}|{{#flag}}on{{/flag}}|{{#xs}}{{.}}{{/xs}}|{{xs.length}}"

    assert Mustache.render(t, %{"p" => %{"q" => "Q"}, "flag" => true, "xs" => ["a", "b"]}) ==
             "Q|on|ab|2"

    assert Mustache.render("{{#xs.length}}some{{/xs.length}}", %{"xs" => []}) == ""
  end

  test "segments give provenance for values and literals" do
    {out, segs} =
      Mustache.render_segments("x={{#ps}}{{v}},{{/ps}}", %{
        "ps" => [%{"v" => "a"}, %{"v" => "b"}]
      })

    assert out == "x=a,b,"
    v1 = Enum.find(segs, &(&1.kind == :val and &1.path == "ps.1.v"))
    assert {v1.s, v1.e} == {4, 5}
    lit = Enum.find(segs, &(&1.kind == :lit and &1.t0 == 0))
    assert {lit.s, lit.e, lit.t1} == {0, 2, 2}
    comma = Enum.filter(segs, &(&1.kind == :lit and &1.t0 == 14))
    assert length(comma) == 2
  end

  test "an unclosed section renders a marker instead of raising" do
    assert Mustache.render("{{#a}}x", %{"a" => true}) =~ "unclosed"
  end
end
