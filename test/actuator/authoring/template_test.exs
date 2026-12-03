defmodule Actuator.Authoring.TemplateTest do
  use ExUnit.Case, async: true
  alias Actuator.Authoring.{Catalog, Template}
  @fixtures Path.expand("../../support/fixtures/catalog", __DIR__)

  setup do
    doc = Catalog.load(@fixtures).specs["lamp"]
    op = doc |> Actuator.ApiSpecs.ApiSpec.operations() |> Enum.find(&(&1.id == "setState"))
    %{doc: doc, op: op}
  end

  test "slots are path params then required body properties", %{doc: doc, op: op} do
    t = Template.from_operation("lamp", doc, op)
    assert Enum.map(t.slots, &{&1.name, &1.in}) == [{"id", :path}, {"state", :body}]
    assert t.method == "put" and t.path == "/devices/{id}/state"
  end

  test "fill renders path and body from bound trigger fields", %{doc: doc, op: op} do
    t = Template.from_operation("lamp", doc, op)

    assert {:ok, req} =
             Template.fill(t, %{"id" => "device", "state" => "state"}, %{
               "device" => "lamp-2",
               "state" => "on"
             })

    assert req.path == "/devices/lamp-2/state" and req.body == %{"state" => "on"}
  end

  test "fill names unfilled slots", %{doc: doc, op: op} do
    t = Template.from_operation("lamp", doc, op)
    assert {:error, ["state"]} = Template.fill(t, %{"id" => "device"}, %{"device" => "lamp-2"})
  end

  test "canonical CIDR narrows to a bare address for an ipv4 slot" do
    assert Template.narrow("10.4.2.17/32", %{"type" => "string", "format" => "ipv4"}) ==
             "10.4.2.17"

    assert Template.narrow("10.4.2.17/32", %{"type" => "string"}) == "10.4.2.17/32"
  end

  test "path parameters come from the path even when the spec declares none" do
    doc = %{"paths" => %{"/devices/{id}/state" => %{"put" => %{"operationId" => "setState"}}}}
    op = %{id: "setState", method: "put", path: "/devices/{id}/state", summary: ""}
    t = Template.from_operation("lazy", doc, op)
    assert Enum.map(t.slots, &{&1.name, &1.in}) == [{"id", :path}]
  end
end
