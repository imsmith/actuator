defmodule Actuator.Journal.LineageTest do
  use ActuatorWeb.ConnCase, async: false

  import Actuator.TransducersFixtures, only: [caller_token: 2]

  alias Actuator.{ApiSpecs, Artifacts, Channel, Journal, Principals, Repo, Transducers, Versions}
  alias Actuator.Authoring.{Catalog, Session}
  alias Actuator.Journal.Export
  alias Actuator.Transducers.Transducer

  @fixtures Path.expand("../../support/fixtures/catalog", __DIR__)

  @lights """
  # Lights

  ```trigger
  id: detection-id
  device: device-id
  state: lamp-state
  ```

  ```action set
  fire lamp setState
  snapshot getDevice
  effect tighten
  id: $device
  state: $state
  ```

  ```scenarios
  every-action-fires
  ```
  """

  setup do
    {:ok, _} = Principals.create("bob", ["approve"])
    catalog = Catalog.load(@fixtures)

    {:ok, v} =
      Session.accept(Session.evaluate(@lights, catalog), "lights", catalog, author: "alice")

    %{catalog: catalog, v: v}
  end

  defp channel(conn), do: put_req_header(conn, "authorization", "Bearer " <> Channel.credential())

  test "accept journals the version with its statement, catalog revision and composition", %{v: v} do
    assert [%{topic: "version.accepted", job_id: nil, event: %{"data" => data}}] =
             Journal.for_version("lights", v.number)

    assert %{"transducer" => "lights", "number" => 1, "label" => label, "statement" => statement} =
             data

    assert label == v.label and statement =~ "lamp"
    assert [path, _revision] = data["catalog"]
    assert path =~ "fixtures/catalog"
    assert Enum.any?(data["composition"], &String.starts_with?(&1, "spec lamp "))
    assert Enum.any?(data["composition"], &String.starts_with?(&1, "terms lights "))
    assert data["dry_run_passed"] == true
    assert [%{"name" => "Every action fires" <> _, "status" => "passed"}] = data["scenarios"]
  end

  test "a deploy carries the lineage and the runtime records it; an altered lineage is refused",
       %{
         conn: conn,
         v: v,
         catalog: catalog
       } do
    {:ok, v} = Versions.approve(v, "bob")
    bundle = Artifacts.bundle(v, catalog: catalog)

    assert [
             %{"type" => "org.actuator.version.accepted"},
             %{"type" => "org.actuator.version.approved"}
           ] =
             Jason.decode!(bundle["lineage.json"])

    carried_ids = bundle["lineage.json"] |> Jason.decode!() |> Enum.map(& &1["id"])

    # Another host: nothing of this version yet.
    Repo.delete_all(Transducer)
    Repo.delete_all(ApiSpecs.ApiSpec)

    conn1 =
      channel(conn) |> post(~p"/channel/deploy", %{"bundle" => bundle, "approved_by" => "bob"})

    assert %{"transducer" => "lights", "version" => 1} = json_response(conn1, 201)

    assert [%{event: %{"data" => %{"entries" => entries, "label" => label}}}] =
             Enum.filter(Journal.for_version("lights", 1), &(&1.topic == "version.lineage"))

    assert label == v.label
    assert Enum.map(entries, & &1["id"]) == carried_ids

    Repo.delete_all(Transducer)
    Repo.delete_all(ApiSpecs.ApiSpec)

    tampered =
      Map.put(bundle, "lineage.json", String.replace(bundle["lineage.json"], "alice", "mallory"))

    conn2 =
      channel(conn) |> post(~p"/channel/deploy", %{"bundle" => tampered, "approved_by" => "bob"})

    assert %{"error" => "lineage altered at entry " <> _} = json_response(conn2, 422)
    assert Transducers.get_by_name("lights") == nil
  end

  test "an export by detection id shows the run and the policy behind it, and verifies", %{
    conn: conn,
    v: v
  } do
    {:ok, v} = Versions.approve(v, "bob")
    {:ok, _} = Versions.deploy(v)
    t = Transducers.get_enabled("lights")
    token = caller_token(t, "sentinel")
    body = %{"id" => "INC-4471", "device" => "lamp-1", "state" => "on"}

    assert %{"job" => job_id} =
             conn |> authed(token) |> post(~p"/t/lights", body) |> json_response(202)

    events = json_response(get(conn, ~p"/t/lights/detections/INC-4471/journal"), 200)
    types = Enum.map(events, & &1["type"])

    assert "org.actuator.run.accepted" in types
    assert "org.actuator.version.accepted" in types
    assert "org.actuator.version.approved" in types
    assert "org.actuator.version.deployed" in types

    assert Enum.any?(
             events,
             &(&1["type"] == "org.actuator.version.accepted" and &1["data"]["statement"] =~ "lamp")
           )

    assert {:ok, %{gaps: g}} = Export.verify(events)
    assert g >= 1

    plain = json_response(get(conn, ~p"/t/lights/jobs/#{job_id}/journal"), 200)
    refute "org.actuator.version.accepted" in Enum.map(plain, & &1["type"])

    with_lineage =
      json_response(get(conn, ~p"/t/lights/jobs/#{job_id}/journal?lineage=true"), 200)

    assert Enum.map(with_lineage, & &1["id"]) == Enum.map(events, & &1["id"])

    assert json_response(get(conn, ~p"/t/lights/detections/INC-0/journal"), 404)
  end
end
