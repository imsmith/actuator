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

  ```scenarios
  every-action-fires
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
    assert {:ok, v} = Session.accept(p, "lights", c, author: "alice")
    assert v.entry_place == "inbox" and v.status == "draft" and v.author == "alice"
    t = Transducers.get_by_name("lights")
    assert is_nil(t.current_version_id)
    assert is_nil(Transducers.get_enabled("lights"))
    assert [%Binding{transition: "set"} = b] = Transducers.list_bindings(v)
    assert Binding.slots_map(b) == %{"id" => "device", "state" => "state"}
    assert b.api_spec.name == "lamp"
    assert YangModules.get_by_name("lights")
    assert ApiSpecs.get_by_name("lamp").base_url == "http://localhost:4100"
  end

  test "accepting twice under one name adds a draft and leaves counts unchanged", %{
    catalog: c,
    projection: p
  } do
    assert {:ok, %{number: 1}} = Session.accept(p, "lights", c, author: "alice")

    before =
      {length(Transducers.list_transducers()), length(YangModules.list_yang_modules()),
       length(ApiSpecs.list_api_specs())}

    assert {:ok, %{number: 2, status: "draft"}} = Session.accept(p, "lights", c, author: "alice")

    assert before ==
             {length(Transducers.list_transducers()), length(YangModules.list_yang_modules()),
              length(ApiSpecs.list_api_specs())}
  end

  test "a projection with diagnostics is refused with them", %{catalog: c} do
    p = Session.evaluate("# X\n", c)
    assert {:error, ["no trigger block" | _]} = Session.accept(p, "x", c, author: "alice")
  end

  test "accept refreshes a stored spec of the same name from the catalog", %{
    catalog: c,
    projection: p
  } do
    {:ok, stale} =
      ApiSpecs.create_api_spec(%{name: "lamp", source: Actuator.ApiSpecsFixtures.valid_yaml()})

    assert {:ok, _} = Session.accept(p, "lights", c, author: "alice")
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

    assert {:ok, _} = Session.accept(p, "lights", c, author: "alice")
    assert ApiSpecs.get_by_name("lamp").base_url == "http://prod.lamp:9000"
  end

  test "a document whose module name is taken by different content is refused", %{
    catalog: c,
    projection: p
  } do
    assert {:ok, _} = Session.accept(p, "porch", c, author: "alice")

    other =
      Session.evaluate(
        "# Lights\n\n```trigger\nwho: device-id\n```\n\n```action a\nfire lamp getDevice\nid: $who\n```\n\n```scenarios\nevery-action-fires\n```\n",
        c
      )

    assert {:error, ["data model lights already exists with different content"]} =
             Session.accept(other, "garage", c, author: "alice")

    assert YangModules.get_by_name("lights").source == p.yang_source
  end

  test "accept stores effect and snapshot on the binding", %{catalog: c} do
    p =
      Session.evaluate(
        "# Lights\n\n```trigger\ndevice: device-id\nstate: lamp-state\n```\n\n```action set\nfire lamp setState\nsnapshot getDevice\neffect tighten\nid: $device\n```\n\n```scenarios\nevery-action-fires\n```\n",
        c
      )

    assert p.diagnostics == []
    assert {:ok, v} = Session.accept(p, "lights", c, author: "alice")

    assert [%Binding{effect: "tighten", snapshot_operation_id: "getDevice"}] =
             Transducers.list_bindings(v)
  end

  test "a change without a snapshot is refused by accept", %{catalog: c} do
    p =
      Session.evaluate(
        "# Lights\n\n```trigger\ndevice: device-id\nstate: lamp-state\n```\n\n```action set\nfire lamp setState\neffect tighten\nid: $device\n```\n",
        c
      )

    assert {:error, ["action set changes configuration without a snapshot" | _]} =
             Session.accept(p, "lights", c, author: "alice")
  end

  @two_lamps """
  # Two lamps

  ```trigger
  device: device-id
  other: device-id
  state: lamp-state
  ```

  ```action first
  fire lamp setState
  snapshot getDevice
  effect tighten
  id: $device
  ```

  ```action second
  fire lamp setState
  snapshot getDevice
  effect tighten
  id: $other
  ```

  ```scenarios
  every-action-fires
  change-refused
  ```
  """

  test "accept is refused without a passing dry run and names the reason", %{catalog: c} do
    # A clean document whose dry run did not pass (an unbound slot is also a diagnostic, which wins).
    p = Session.evaluate(@two_lamps, c)

    p = %{
      p
      | dry_run: %{p.dry_run | passed?: false, reasons: ["action first: slot state is unbound"]}
    }

    assert {:error,
            ["a dry run and its scenarios are required", "action first: slot state is unbound"]} =
             Session.accept(p, "lights", c, author: "alice")

    assert {:error, ["a dry run and its scenarios are required"]} =
             Session.accept(%{p | dry_run: nil}, "lights", c, author: "alice")
  end

  test "accept is refused when a scenario fails", %{catalog: c} do
    p =
      Session.evaluate(
        @two_lamps <>
          "\n```scenario Never\nWhen the version runs\nThen first does not fire\n```\n",
        c
      )

    assert {:error, ["scenario Never failed at: first does not fire" <> _]} =
             Session.accept(p, "lights", c, author: "alice")
  end

  test "an accepted version carries its dry run, scenarios and results", %{catalog: c} do
    {:ok, v} = Session.accept(Session.evaluate(@two_lamps, c), "lights", c, author: "alice")
    assert v.dry_run =~ "passed yes"

    assert v.scenarios =~ "Feature: lights version 1" and
             v.scenarios =~ "Scenario: Every action fires"

    assert v.scenario_results =~
             ~r/^scenario \{Every action fires on the sample detection\} passed \{\}$/m
  end

  test "no scenarios at all is refused", %{catalog: c} do
    p =
      Session.evaluate(
        String.replace(@two_lamps, "```scenarios\nevery-action-fires\nchange-refused\n```\n", ""),
        c
      )

    assert p.scenarios == []

    assert {:error, ["a dry run and its scenarios are required" | _]} =
             Session.accept(p, "lights", c, author: "alice")
  end

  test "a scenario name with braces round-trips through the results and approves", %{catalog: c} do
    p =
      Session.evaluate(
        @two_lamps <>
          "\n```scenario a } b { c\nWhen the version runs\nThen every action fires\n```\n",
        c
      )

    assert {:ok, v} = Session.accept(p, "lights", c, author: "alice")
    {:ok, _} = Actuator.Principals.create("bob", ["approve"])
    assert {:ok, _} = Actuator.Versions.approve(v, "bob")
  end

  test "accept stores the extra columns a front end hands it", %{catalog: c, projection: p} do
    assert {:ok, v} =
             Session.accept(p, "lights", c,
               author: "alice",
               extra: %{author_record: "name lights\n", policies: "", rule: "rule lights {\n}\n"}
             )

    assert v.author_record == "name lights\n" and v.rule =~ "rule lights"
  end
end
