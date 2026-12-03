defmodule Actuator.Authoring.SimulateTest do
  use ExUnit.Case, async: true
  alias Actuator.Authoring.{Catalog, Derive, Document, Simulate}
  @fixtures Path.expand("../../support/fixtures/catalog", __DIR__)

  defp prepare(md) do
    catalog = Catalog.load(@fixtures)
    doc = Document.parse(md)
    resolved = Derive.resolve_actions(doc, catalog)
    terms = Derive.terms(doc, catalog)
    {:ok, net} = ExCpn.parse(Derive.net(doc, resolved))
    {net, resolved, Derive.sample(doc, terms)}
  end

  @trigger "```trigger\ndevice: device-id\nstate: lamp-state\n```\n"

  test "the lamp document fires one step with a rendered request" do
    {net, resolved, sample} =
      prepare("# Lights\n\n#{@trigger}\n```action set\nfire lamp setState\nid: $device\n```\n")

    %{fired: [step], marking: marking} = Simulate.run(net, resolved, sample)
    assert step.transition == "set"
    assert step.request.method == "put"
    assert step.request.path == "/devices/example-device/state"
    assert step.request.body == %{"state" => "on"}
    assert step.unfilled == []
    assert marking["inbox"] == [] and length(marking["done"]) == 1
  end

  test "a slot bound to a field the trigger lacks is reported unfilled" do
    {net, resolved, sample} =
      prepare(
        "# Lights\n\n#{@trigger}\n```action set\nfire lamp setState\nid: $device\nstate: $nothing\n```\n"
      )

    %{fired: [step]} = Simulate.run(net, resolved, sample)
    assert step.unfilled == ["state"] and step.request == nil
  end

  test "a tighten step shows its snapshot and its reversal" do
    {net, resolved, sample} =
      prepare(
        "# Lights\n\n#{@trigger}\n```action set\nfire lamp setState\nsnapshot getDevice\neffect tighten\nid: $device\n```\n"
      )

    %{fired: [step]} = Simulate.run(net, resolved, sample)
    assert step.snapshot.method == "get" and step.snapshot.path == "/devices/example-device"
    assert step.request.path == "/devices/example-device/state"
    assert step.reversal.path == "/devices/example-device/state"
    # The stand-in before-state differs from the change so the reversal reads as one.
    assert step.request.body == %{"state" => "on"} and step.reversal.body == %{"state" => "off"}
  end

  test "an observe step has neither snapshot nor reversal" do
    {net, resolved, sample} =
      prepare("# Lights\n\n#{@trigger}\n```action get\nfire lamp getDevice\nid: $device\n```\n")

    %{fired: [step]} = Simulate.run(net, resolved, sample)
    assert step.snapshot == nil and step.reversal == nil
  end

  test "an empty enum in the snapshot response does not crash the simulation" do
    catalog = Catalog.load(@fixtures)

    doc =
      catalog.specs["lamp"]
      |> put_in(
        [
          "paths",
          "/devices/{id}",
          "get",
          "responses",
          "200",
          "content",
          "application/json",
          "schema",
          "properties",
          "state",
          "enum"
        ],
        []
      )

    catalog = %{catalog | specs: Map.put(catalog.specs, "lamp", doc)}

    d =
      Document.parse(
        "# Lights\n\n#{@trigger}\n```action set\nfire lamp setState\nsnapshot getDevice\neffect tighten\nid: $device\n```\n"
      )

    resolved = Derive.resolve_actions(d, catalog)
    {:ok, net} = ExCpn.parse(Derive.net(d, resolved))
    %{fired: [step]} = Simulate.run(net, resolved, Derive.sample(d, Derive.terms(d, catalog)))
    assert step.reversal
  end

  @relax_doc "# Lights\n\n```trigger\ndevice: device-id\nother: device-id\nstate: lamp-state\n```\n\n```action first\nfire lamp setState\nsnapshot getDevice\neffect tighten\nid: $device\nstate: $state\n```\n\n```action second\nfire lamp setState\nsnapshot getDevice\neffect relax\nid: $other\nstate: $state\n```\n"

  test "a relax step is gated: open by default, and a closed gate rejects the run and sets earlier changes back" do
    {net, resolved, sample} = prepare(@relax_doc)

    %{fired: [first, second], outcome: :contained} = Simulate.run(net, resolved, sample)
    assert first.gate == nil and second.gate == :open and second.status == 200

    %{
      fired: [_, second],
      outcome: :rejected,
      failed: "second",
      reversed: ["first"],
      left_in_effect: []
    } =
      Simulate.run(net, resolved, sample, gate: :closed)

    assert second.gate == :closed and second.status == 403
  end
end
