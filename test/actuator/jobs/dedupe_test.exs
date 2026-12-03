defmodule Actuator.Jobs.DedupeTest do
  use Actuator.DataCase, async: false

  import Actuator.TransducersFixtures

  alias Actuator.{Artifacts, Jobs, Principals, Repo, Transducers, Versions}
  alias Actuator.Authoring.{Catalog, Session}
  alias Actuator.Jobs.Dedupe

  @fixtures Path.expand("../../support/fixtures/catalog", __DIR__)

  @doc_with_id """
  # Lights

  ```trigger
  id: detection-id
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

  defp accepted(doc, name) do
    c = Catalog.load(@fixtures)
    {:ok, v} = Session.accept(Session.evaluate(doc, c), name, c, author: "alice")
    {:ok, _} = Principals.create("bob-#{name}", ["approve"])
    {:ok, v} = Versions.approve(v, "bob-#{name}")
    {:ok, v} = Versions.deploy(v)
    {Transducers.get_enabled(name), v}
  end

  test "the accepted version records its detection id field and statement, and they travel in the artifacts" do
    {_t, v} = accepted(@doc_with_id, "lights")
    assert v.detection_id_field == "id"
    assert v.statement =~ "lamp"

    bundle = Artifacts.bundle(v)
    assert bundle["manifest.tcl"] =~ "detection_id_field id"
    assert {:ok, loaded} = Artifacts.load(bundle)
    assert loaded.attrs.detection_id_field == "id"
    assert loaded.attrs.statement == v.statement
  end

  test "key and existing: the id within the window, not after it, not in another transducer" do
    {t, v} = accepted(@doc_with_id, "lights")
    token = %{"id" => "evt-1", "device" => "lamp-1", "state" => "on"}
    assert Dedupe.key(v, token) == "evt-1"
    assert Dedupe.key(v, Map.delete(token, "id")) == nil
    assert Dedupe.existing(t, "evt-1") == nil

    job = Jobs.enqueue(t, token)
    assert %{id: id} = Dedupe.existing(t, "evt-1")
    assert id == job.id

    other = transducer_fixture()
    assert Dedupe.existing(other, "evt-1") == nil

    Repo.query!("UPDATE jobs SET inserted_at = datetime('now', '-2 hours') WHERE id = ?", [job.id])

    assert Dedupe.existing(t, "evt-1") == nil
  end

  test "two identical detections at the same moment start one run (review: the check is inside the lock)" do
    {t, _v} = accepted(@doc_with_id, "lights")
    token = %{"id" => "evt-9", "device" => "lamp-1", "state" => "on"}

    results =
      1..6
      |> Task.async_stream(fn _ -> Jobs.enqueue_detection(t, token) end, timeout: :infinity)
      |> Enum.map(fn {:ok, r} -> r end)

    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert Enum.count(results, &match?({:duplicate, _}, &1)) == 5
    assert [%{detection_id: "evt-9"}] = Jobs.recent(t)
  end

  test "the detection id is read from the version deployed at enqueue, not the caller's guess" do
    {t, _v} = accepted(@doc_with_id, "lights")

    assert {:ok, job} =
             Jobs.enqueue_detection(t, %{"id" => "evt-1", "device" => "d", "state" => "on"})

    assert job.detection_id == "evt-1"

    assert {:duplicate, %{id: id}} =
             Jobs.enqueue_detection(t, %{"id" => "evt-1", "device" => "x", "state" => "off"})

    assert id == job.id
  end

  test "a version without a detection-id field has no key" do
    v = %Versions.Version{detection_id_field: nil}
    assert Dedupe.key(v, %{"id" => "evt-1"}) == nil
    t = transducer_fixture()
    assert t.dedupe_window_s == 3600
  end
end
