defmodule Actuator.Authoring.AcceptTest do
  use Actuator.DataCase, async: false
  alias Actuator.{ApiSpecs, Transducers, YangModules}
  alias Actuator.Authoring.{Catalog, Session}
  alias Actuator.Transducers.Binding
  @fixtures Path.expand("../../support/fixtures/catalog", __DIR__)

  @lights """
  # Lights

  ```trigger
  device: device-id
  state: lamp-state
  ```

  ```action set
  fire lamp setState
  id: $device
  ```
  """

  setup do
    catalog = Catalog.load(@fixtures)
    %{catalog: catalog, projection: Session.evaluate(@lights, catalog)}
  end

  test "accept creates the module, the spec, the transducer and a slot-bound binding", %{
    catalog: c,
    projection: p
  } do
    assert {:ok, t} = Session.accept(p, "lights", c)
    assert t.entry_place == "inbox" and t.name == "lights"
    assert [%Binding{transition: "set"} = b] = Transducers.list_bindings(t)
    assert Binding.slots_map(b) == %{"id" => "device", "state" => "state"}
    assert b.api_spec.name == "lamp"
    assert YangModules.get_by_name("lights")
    assert ApiSpecs.get_by_name("lamp").base_url == "http://localhost:4100"
  end

  test "accepting twice under one name is refused and leaves counts unchanged", %{
    catalog: c,
    projection: p
  } do
    assert {:ok, _} = Session.accept(p, "lights", c)

    before =
      {length(Transducers.list_transducers()), length(YangModules.list_yang_modules()),
       length(ApiSpecs.list_api_specs())}

    assert {:error, %Ecto.Changeset{}} = Session.accept(p, "lights", c)

    assert before ==
             {length(Transducers.list_transducers()), length(YangModules.list_yang_modules()),
              length(ApiSpecs.list_api_specs())}
  end

  test "a projection with diagnostics is refused with them", %{catalog: c} do
    p = Session.evaluate("# X\n", c)
    assert {:error, ["no trigger block" | _]} = Session.accept(p, "x", c)
  end

  test "accept refreshes a stored spec of the same name from the catalog", %{
    catalog: c,
    projection: p
  } do
    {:ok, stale} =
      ApiSpecs.create_api_spec(%{name: "lamp", source: Actuator.ApiSpecsFixtures.valid_yaml()})

    assert {:ok, _} = Session.accept(p, "lights", c)
    fresh = ApiSpecs.get_api_spec!(stale.id)
    assert fresh.source == Jason.encode!(c.specs["lamp"])
    assert fresh.base_url == stale.base_url
  end

  test "a stored spec keeps its base_url when refreshed", %{catalog: c, projection: p} do
    {:ok, _} =
      ApiSpecs.create_api_spec(%{
        name: "lamp",
        source: Actuator.ApiSpecsFixtures.valid_yaml(),
        base_url: "http://prod.lamp:9000"
      })

    assert {:ok, _} = Session.accept(p, "lights", c)
    assert ApiSpecs.get_by_name("lamp").base_url == "http://prod.lamp:9000"
  end

  test "a document whose module name is taken by different content is refused", %{
    catalog: c,
    projection: p
  } do
    assert {:ok, _} = Session.accept(p, "porch", c)

    other =
      Session.evaluate(
        "# Lights\n\n```trigger\nwho: device-id\n```\n\n```action a\nfire lamp getDevice\nid: $who\n```\n",
        c
      )

    assert {:error, ["data model lights already exists with different content"]} =
             Session.accept(other, "garage", c)

    assert YangModules.get_by_name("lights").source == p.yang_source
  end

  test "accept stores effect and snapshot on the binding", %{catalog: c} do
    p =
      Session.evaluate(
        "# Lights\n\n```trigger\ndevice: device-id\nstate: lamp-state\n```\n\n```action set\nfire lamp setState\nsnapshot getDevice\neffect tighten\nid: $device\n```\n",
        c
      )

    assert p.diagnostics == []
    assert {:ok, t} = Session.accept(p, "lights", c)

    assert [%Binding{effect: "tighten", snapshot_operation_id: "getDevice"}] =
             Transducers.list_bindings(t)
  end

  test "a change without a snapshot is refused by accept", %{catalog: c} do
    p =
      Session.evaluate(
        "# Lights\n\n```trigger\ndevice: device-id\nstate: lamp-state\n```\n\n```action set\nfire lamp setState\neffect tighten\nid: $device\n```\n",
        c
      )

    assert {:error, ["action set changes configuration without a snapshot" | _]} =
             Session.accept(p, "lights", c)
  end
end
