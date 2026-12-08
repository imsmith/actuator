defmodule Actuator.Authoring.Vocabulary.ThingsTest do
  use ExUnit.Case, async: true

  alias Actuator.Authoring.Vocabulary.Things

  setup do
    {:ok, doc} = Jason.decode(File.read!("catalog/specs/home.json"))
    %{things: Things.from_spec("home", doc)}
  end

  test "home spec yields sensor and light with their operations", %{things: things} do
    assert %{
             name: "light",
             put: %{id: "setLightState", method: "put", path: "/lights/{id}/state"}
           } =
             light = Things.find(things, "lamps")

    assert light.get.id == "getLightState"
    assert light.set == %{"state" => %{"type" => "string", "enum" => ["on", "off"]}}

    assert %{name: "sensor", put: nil, get: %{id: "getSensor"}} =
             sensor = Things.find(things, "occupancy")

    assert sensor.fields["presence"]["type"] == "boolean"
    assert Things.find(things, "toaster") == nil
  end

  test "kv resolves k=v against the fields and a bare value against the writable enum", %{
    things: things
  } do
    light = Things.find(things, "light")
    sensor = Things.find(things, "sensor")
    assert Things.kv(light, "on") == %{field: "state", value: "on", type: "enumeration"}
    assert Things.kv(light, "state=off") == %{field: "state", value: "off", type: "enumeration"}

    assert Things.kv(sensor, "presence=true") == %{
             field: "presence",
             value: "true",
             type: "boolean"
           }

    assert Things.kv(light, "purple") == nil
  end

  test "the other value of a two-valued enum", %{things: things} do
    assert Things.other(Things.find(things, "light"), "state", "on") == "off"
  end

  test "durations" do
    assert Things.duration("10 minutes") == {:ok, "10min"}
    assert Things.duration("ten minutes") == {:ok, "10min"}
    assert Things.duration("2 h") == {:ok, "2h"}
    assert Things.duration("soon") == :error
  end
end
