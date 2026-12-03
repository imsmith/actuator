defmodule ActuatorWeb.ListenerSpecControllerTest do
  use ActuatorWeb.ConnCase, async: true

  import Actuator.TransducersFixtures

  setup %{conn: conn} do
    t = transducer_fixture(%{name: "lights"})
    off = transducer_fixture(%{name: "dark", enabled: false})

    %{conn: conn, transducer: t, disabled: off}
  end

  test "describes every enabled transducer as a POST path", %{conn: conn} do
    doc = conn |> get(~p"/t/openapi.json") |> json_response(200)
    assert doc["openapi"] == "3.0.3"
    assert %{"post" => %{"operationId" => "actuate-lights"} = op} = doc["paths"]["/t/lights"]
    assert op["security"] == [%{"caller" => []}]

    assert %{"type" => "http", "scheme" => "bearer"} =
             doc["components"]["securitySchemes"]["caller"]

    assert op["responses"]["401"]
    refute Map.has_key?(doc["paths"], "/t/dark")
    assert op["responses"]["202"]["$ref"] == "#/components/responses/Accepted"
    assert %{"get" => %{"operationId" => "job-lights"}} = doc["paths"]["/t/lights/jobs/{id}"]
    assert %{"get" => %{"operationId" => "mttc-lights"}} = doc["paths"]["/t/lights/mttc"]

    assert [
             %{"title" => "m:request"},
             %{"title" => "corroboration"},
             %{"title" => "confirmation"}
           ] =
             get_in(op, ["requestBody", "content", "application/json", "schema", "anyOf"])

    refute Map.has_key?(doc, "security")
    assert [%{"url" => "http://" <> _}] = doc["servers"]
  end
end
