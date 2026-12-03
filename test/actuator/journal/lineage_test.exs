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

  test "an export with lineage verifies when the version retired right after the run (review: chain order)",
       %{v: v, catalog: catalog} do
    {:ok, v} = Versions.approve(v, "bob")
    {:ok, _} = Versions.deploy(v)
    t = Transducers.get_enabled("lights")
    job = Actuator.Jobs.enqueue(t, %{"id" => "INC-1", "device" => "lamp-1", "state" => "on"})

    # version 2 deploys while the job is queued: version 1 is retiring and retires when the job ends
    {:ok, v2} =
      Session.accept(Session.evaluate(@lights, catalog), "lights", catalog, author: "alice")

    {:ok, v2} = Versions.approve(v2, "bob")
    {:ok, _} = Versions.deploy(v2)

    Req.Test.set_req_test_to_shared(%{})
    on_exit(fn -> Req.Test.set_req_test_to_private(%{}) end)

    Req.Test.stub(Actuator.Transducers.Action, fn conn ->
      Req.Test.json(conn, %{"id" => "lamp-1", "labels" => [v.label]})
    end)

    :ok = Actuator.Jobs.work()

    job = Actuator.Jobs.get("lights", job.id)
    assert Versions.get!(v.id).status == "retired"
    events = Export.with_lineage(job)
    assert "org.actuator.version.retired" in Enum.map(events, & &1["type"])
    assert {:ok, _} = Export.verify(events)
  end

  test "a lineage that describes another version, or lacks the acceptance, is refused", %{
    conn: conn,
    v: v,
    catalog: catalog
  } do
    {:ok, v} = Versions.approve(v, "bob")
    bundle = Artifacts.bundle(v, catalog: catalog)

    # a genuine lineage, but of another policy
    {:ok, o} =
      Session.accept(Session.evaluate(@lights, catalog), "other-lights", catalog, author: "alice")

    other = Artifacts.bundle(o, catalog: catalog)["lineage.json"]
    assert {:ok, _} = Export.verify(Jason.decode!(other))

    Repo.delete_all(Transducer)
    Repo.delete_all(ApiSpecs.ApiSpec)

    conn1 =
      channel(conn)
      |> post(~p"/channel/deploy", %{
        "bundle" => Map.put(bundle, "lineage.json", other),
        "approved_by" => "bob"
      })

    assert %{"error" => "lineage does not describe" <> _} = json_response(conn1, 422)

    only_approved =
      bundle["lineage.json"]
      |> Jason.decode!()
      |> Enum.reject(&(&1["type"] == "org.actuator.version.accepted"))
      |> Jason.encode!()

    conn2 =
      channel(conn)
      |> post(~p"/channel/deploy", %{
        "bundle" => Map.put(bundle, "lineage.json", only_approved),
        "approved_by" => "bob"
      })

    assert %{"error" => "lineage does not describe" <> _} = json_response(conn2, 422)
    assert Transducers.get_by_name("lights") == nil

    # the recorded lineage names the batch it holds
    conn3 =
      channel(conn) |> post(~p"/channel/deploy", %{"bundle" => bundle, "approved_by" => "bob"})

    assert json_response(conn3, 201)

    assert [%{event: %{"data" => %{"sha256" => sha}}}] =
             Enum.filter(Journal.for_version("lights", 1), &(&1.topic == "version.lineage"))

    assert sha == Artifacts.sha256(bundle["lineage.json"])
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

    assert {:ok, _} = Export.verify(events)

    plain = json_response(get(conn, ~p"/t/lights/jobs/#{job_id}/journal"), 200)
    refute "org.actuator.version.accepted" in Enum.map(plain, & &1["type"])

    with_lineage =
      json_response(get(conn, ~p"/t/lights/jobs/#{job_id}/journal?lineage=true"), 200)

    assert Enum.map(with_lineage, & &1["id"]) == Enum.map(events, & &1["id"])

    assert json_response(get(conn, ~p"/t/lights/detections/INC-0/journal"), 404)
  end
end
