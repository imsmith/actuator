defmodule Actuator.AuthoringHome do
  @moduledoc "The Home demo as test data: the three heard lines and the context the stages need."

  alias Actuator.Authoring.Defaults
  alias Actuator.Authoring.Vocabulary.{Civ, Grammar, Things}

  @lines [
    ~s(WHEN THING "sensor" CHANGE "presence=true" OBJECT.EDIT THING "light" DIFFERENCE "off" CHANGE "on"   ; when the presence sensor detects someone is there, turn on the lights.),
    ~s(WHEN THING "sensor" DIFFERENCE "presence=false" TIME "10 minutes" OBJECT.EDIT THING "light" DIFFERENCE "on" CHANGE "off"   ; after 10 minutes of no one there, turn off the lights.),
    ~s(WHEN THING "sensor" CHANGE "presence=true" OBJECT.EDIT THING "light" DIFFERENCE "on" CHANGE "off" [modality=forbidden]   ; never turn the lights off when someone is there.)
  ]

  def lines, do: @lines

  def things do
    {:ok, doc} = Jason.decode(File.read!("catalog/specs/home.json"))
    Things.from_spec("home", doc)
  end

  def grammar do
    {:ok, g} = Grammar.parse(Defaults.grammar())
    g
  end

  def civ do
    {:ok, civ} = Civ.load("catalog/vocabulary")
    civ
  end

  def ctx, do: %{grammar: grammar(), things: things(), civ: civ(), pkg: "home", mod: "HOME"}
end
