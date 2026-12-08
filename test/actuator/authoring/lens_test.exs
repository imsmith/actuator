defmodule Actuator.Authoring.LensTest do
  use ExUnit.Case, async: true

  import Actuator.AuthoringHome
  alias Actuator.Authoring.{Defaults, Lens, Policy, Rule}

  setup do
    {ps, []} = Policy.from_lines(lines(), ctx())
    {text, segs} = Rule.render(ps, Defaults.code(), ctx())
    %{ps: ps, text: text, segs: segs}
  end

  test "changing \"on\" to \"off\" in the rule is an info edit on acts.0.to", %{
    ps: ps,
    text: text,
    segs: segs
  } do
    new = String.replace(text, ~s(?light "on"), ~s(?light "off"), global: false)
    assert {:info, "policies.0.acts.0.to", "off"} = Lens.edit(text, new, segs)
    {:ok, lines} = Lens.apply_info(lines(), ps, grammar(), "policies.0.acts.0.to", "off")

    assert hd(lines) ==
             ~s(WHEN THING "sensor" CHANGE "presence=true" OBJECT.EDIT THING "light" DIFFERENCE "off" CHANGE "off"   ; when the presence sensor detects someone is there, turn on the lights.)

    assert tl(lines) == tl(lines())
  end

  test "editing the trigger literal and the dwell route to kv and time", %{ps: ps} do
    {:ok, l} = Lens.apply_info(lines(), ps, grammar(), "policies.0.trig.lit", "false")
    assert hd(l) =~ ~s(CHANGE "presence=false")
    {:ok, l} = Lens.apply_info(lines(), ps, grammar(), "policies.1.trig.dur", "5min")
    assert Enum.at(l, 1) =~ ~s(TIME "5 minutes")
    assert Lens.apply_info(lines(), ps, grammar(), "policies.9.acts.0.to", "x") == :error
  end

  test "renaming prior_ to was_ once is a frame edit", %{text: text, segs: segs} do
    new = String.replace(text, "set prior_light", "set was_light", global: false)
    assert {:frame, {t0, t1}, repl} = Lens.edit(text, new, segs)
    tmpl = Lens.apply_frame(Defaults.code(), {t0, t1}, repl)
    assert tmpl =~ "set was_{{thing}} = [{{MOD}}::{{get}} ?{{thing}}]"
    refute tmpl =~ "set prior_{{thing}}"
  end

  test "a comment added at the end of a frame line is a frame edit", %{text: text, segs: segs} do
    new = String.replace(text, "_REVERT {", "_REVERT {   ; undo", global: false)
    assert {:frame, {t0, t1}, repl} = Lens.edit(text, new, segs)
    assert repl =~ "; undo"
    assert Lens.apply_frame(Defaults.code(), {t0, t1}, repl) =~ "when {{EV}}_REVERT {   ; undo"
  end

  test "an unchanged text is derived; a derived span edit is derived", %{text: text, segs: segs} do
    assert Lens.edit(text, text, segs) == :derived
    new = String.replace(text, "urn:actuator:home#1", "urn:actuator:home#9", global: false)
    assert Lens.edit(text, new, segs) == :derived
  end

  test "an edit spanning a value and frame is both", %{text: text, segs: segs} do
    new = String.replace(text, ~s(?light "on"]), ~s(?lamp "on" now]), global: false)
    assert Lens.edit(text, new, segs) == :both
  end

  test "marks are the information spans", %{text: text, segs: segs} do
    marks = Lens.marks(segs)
    assert Enum.any?(marks, fn {s, e} -> binary_part(text, s, e - s) == "light" end)
    refute Enum.any?(marks, fn {s, e} -> binary_part(text, s, e - s) == "CMD_HOME" end)
  end
end
