defmodule Actuator.Authoring.Vocabulary.ReadingTest do
  use ExUnit.Case, async: true

  alias Actuator.Authoring.Defaults
  alias Actuator.Authoring.Vocabulary.{Civ, Reading, Things}

  @home "when the presence sensor detects someone is there, turn on the lights. after 10 minutes of no one there, turn off the lights. never turn the lights off when someone is there."

  setup do
    {:ok, civ} = Civ.load("catalog/vocabulary")
    {:ok, doc} = Jason.decode(File.read!("catalog/specs/home.json"))
    {:ok, rules} = Reading.parse(Defaults.reading())
    %{ctx: %{reading: rules, civ: civ, things: Things.from_spec("home", doc), last_thing: nil}}
  end

  test "the three Home sentences tighten to the prototype's lines", %{ctx: ctx} do
    {results, ctx} = Reading.tighten(@home, ctx)

    assert results == [
             ok:
               ~s(WHEN THING "sensor" CHANGE "presence=true" OBJECT.EDIT THING "light" DIFFERENCE "off" CHANGE "on"   ; when the presence sensor detects someone is there, turn on the lights.),
             ok:
               ~s(WHEN THING "sensor" DIFFERENCE "presence=false" TIME "10 minutes" OBJECT.EDIT THING "light" DIFFERENCE "on" CHANGE "off"   ; after 10 minutes of no one there, turn off the lights.),
             ok:
               ~s(WHEN THING "sensor" CHANGE "presence=true" OBJECT.EDIT THING "light" DIFFERENCE "on" CHANGE "off" [modality=forbidden]   ; never turn the lights off when someone is there.)
           ]

    assert ctx.last_thing.name == "sensor"
  end

  test "anaphora carries across calls", %{ctx: ctx} do
    {_, ctx} = Reading.tighten("when the sensor sees someone, turn on the lights.", ctx)
    {[ok: line], _} = Reading.tighten("after ten minutes of nobody, turn off the lights.", ctx)
    assert line =~ ~s(WHEN THING "sensor" DIFFERENCE "presence=false" TIME "10 minutes")
  end

  test "an unreadable sentence is a hint and the others still read", %{ctx: ctx} do
    {[hint: msg, ok: _], _} =
      Reading.tighten("fly me to the moon. when someone is there, turn on the lights.", ctx)

    assert msg == "could not read: \"fly me to the moon.\" — no reading pattern matches"
  end

  test "a reading line without => is an error with its line" do
    assert {:error, {2, "pattern => template"}} = Reading.parse("; ok\nnope\n")
  end
end
