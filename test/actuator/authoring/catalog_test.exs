defmodule Actuator.Authoring.CatalogTest do
  use ExUnit.Case, async: true
  alias Actuator.Authoring.Catalog
  @fixtures Path.expand("../../support/fixtures/catalog", __DIR__)

  test "loads specs, terms and actions by name" do
    c = Catalog.load(@fixtures)
    assert %{"paths" => _} = c.specs["lamp"]

    assert Map.keys(c.terms) |> Enum.sort() == [
             "address",
             "detection-id",
             "device-id",
             "gateway-name",
             "hostname",
             "lamp-state"
           ]

    assert c.actions["lamp-set-state"] =~ "fire lamp setState"
  end

  test "a spec without paths is skipped by name and the rest load" do
    c = Catalog.load(@fixtures)
    assert Enum.any?(c.skipped, fn {p, _} -> String.ends_with?(p, "specs/broken.json") end)
    assert Map.has_key?(c.specs, "lamp")
  end

  test "an absent directory loads as empty" do
    c = Catalog.load("/nonexistent/catalog")
    assert c.specs == %{} and c.terms == %{} and c.actions == %{}
  end

  test "update on a non-repository returns an error" do
    dir = Path.join(System.tmp_dir!(), "actuator-catalog-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    assert {:error, _} = Catalog.update(dir)
  end

  test "scenario features load and a broken one is skipped" do
    c = Catalog.load(@fixtures)

    assert %{"every-action-fires" => %{scenarios: [_]}, "change-refused" => %{scenarios: [_]}} =
             c.scenarios

    assert Enum.any?(c.skipped, fn {file, _} -> String.ends_with?(file, "broken.feature") end)
  end
end
