defmodule Actuator.Authoring.Vocabulary.CivTest do
  use ExUnit.Case, async: true

  alias Actuator.Authoring.Vocabulary.Civ

  test "turn resolves to OBJECT.EDIT through the overlay and carries first-alternative facets" do
    {:ok, civ} = Civ.load("catalog/vocabulary")
    assert %{id: "OBJECT.EDIT", name: "Edit"} = e = Civ.for_verb(civ, "turn")
    assert e.facets["reversibility"] == "reversible"
    assert e.facets["consent"] == "none"
    assert %{id: "OBJECT.EDIT"} = Civ.for_verb(civ, "Modify")
    assert %{id: "CONTROL.EXECUTE"} = Civ.for_verb(civ, "run")
    assert Civ.for_verb(civ, "zzz") == nil
    assert %{id: "OBJECT.DELETE"} = Civ.get(civ, "OBJECT.DELETE")
  end

  test "the catalog loads the vocabulary kind" do
    cat = Actuator.Authoring.Catalog.load("catalog")
    assert %Civ{} = cat.civ
    assert cat.skipped == []
  end

  test "a missing directory is an error, not a crash" do
    assert {:error, _} = Civ.load("catalog/nope")
  end
end
