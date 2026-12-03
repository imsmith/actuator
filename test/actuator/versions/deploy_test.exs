defmodule Actuator.Versions.DeployTest do
  use Actuator.DataCase, async: false

  import Actuator.TransducersFixtures
  import Actuator.ApiSpecsFixtures
  alias Actuator.{ApiSpecs, Artifacts, Jobs, Journal, Repo, Transducers, Versions}
  alias Actuator.Transducers.Action

  setup do
    {:ok, _} = Actuator.Principals.create("bob", ["approve"])
    :ok
  end

  defp approved_draft(t, author \\ "alice") do
    {:ok, v} =
      Versions.create_draft(t, verified(%{source: other_source(), entry_place: "inbox"}), author)

    {:ok, v} = Versions.approve(v, "bob")
    v
  end

  test "an in-flight run finishes on its version; new detections run on the new one" do
    t = transducer_fixture()
    v1 = Versions.current(t)
    old_job = Jobs.enqueue(t, %{"x" => 1})
    v2 = approved_draft(t)
    {:ok, v2} = Versions.deploy(v2)
    t = Transducers.get_transducer!(t.id)
    new_job = Jobs.enqueue(t, %{"x" => 2})
    assert Versions.get!(v1.id).status == "retiring"
    assert new_job.version_id == v2.id
    :ok = Jobs.work()
    assert Jobs.get(t.name, old_job.id).version_id == v1.id
    assert Jobs.get(t.name, old_job.id).status == "contained"
    assert Versions.get!(v1.id).status == "retired"
    assert t.source == v2.source
  end

  test "a previous version with no run on it retires at once" do
    t = transducer_fixture()
    v1 = Versions.current(t)
    {:ok, _} = Versions.deploy(approved_draft(t))
    assert %{status: "retired", retired_at: %DateTime{}} = Versions.get!(v1.id)
  end

  test "deploying a draft is refused" do
    t = transducer_fixture()

    {:ok, v2} =
      Versions.create_draft(t, verified(%{source: t.source, entry_place: "inbox"}), "alice")

    assert {:error, {:status, "draft"}} = Versions.deploy(v2)
  end

  test "deploy and retire are journaled without a job" do
    t = transducer_fixture()
    {:ok, _} = Versions.deploy(approved_draft(t))

    entries =
      Repo.all(
        from e in Journal.Entry,
          where: is_nil(e.job_id),
          order_by: e.id,
          select: {e.topic, e.event}
      )

    topics = Enum.map(entries, &elem(&1, 0))
    assert "version.deployed" in topics and "version.retired" in topics

    {_, %{"data" => data}} =
      entries |> Enum.reverse() |> Enum.find(&(elem(&1, 0) == "version.deployed"))

    assert %{"transducer" => _, "number" => 2, "previous" => 1, "approved_by" => "bob"} = data
  end

  test "a spec that changes under a bound version keeps the old content for that version" do
    Req.Test.set_req_test_to_shared(%{})
    on_exit(fn -> Req.Test.set_req_test_to_private(%{}) end)
    Req.Test.stub(Action, fn conn -> Req.Test.json(conn, %{"ok" => true}) end)
    spec = api_spec_fixture(%{name: "lamp", source: lamp_json(), base_url: "http://lamp.test"})
    t = transducer_fixture()
    v1 = Versions.current(t)

    {:ok, _} =
      Transducers.bind(v1, "handle", spec, "setState", %{"id" => "id", "state" => "state"})

    job = Jobs.enqueue(t, %{"id" => "lamp-1", "state" => "on"})

    # The same name arrives with content that no longer has setState.
    without =
      lamp_json()
      |> Jason.decode!()
      |> update_in(["paths"], &Map.delete(&1, "/devices/{id}/state"))
      |> Jason.encode!()

    {:ok, fresh} = Artifacts.upsert_spec(%{name: "lamp", source: without, secret_name: nil})
    assert fresh.name == "lamp" and fresh.id != spec.id
    assert %{name: "lamp-" <> _} = ApiSpecs.get_api_spec!(spec.id)

    :ok = Jobs.work()
    assert %{status: "contained"} = Jobs.get(t.name, job.id)
  end

  test "a run on a version that is not bindable closes failed instead of staying running" do
    t = transducer_fixture()
    job = Jobs.enqueue(t, %{"x" => 1})
    v = Versions.current(t)

    Repo.query!("UPDATE transducer_versions SET source = 'not a net' WHERE id = ?", [v.id])
    :ok = Jobs.work()
    assert %{status: "failed", code: 500, result: %{"error" => _}} = Jobs.get(t.name, job.id)
  end

  test "retirement with the journal down leaves the version retiring and the job closed" do
    t = transducer_fixture()
    v1 = Versions.current(t)
    job = Jobs.enqueue(t, %{"x" => 1})
    {:ok, _} = Versions.deploy(approved_draft(t))
    assert Versions.get!(v1.id).status == "retiring"
    Repo.query!("DROP TABLE journal")
    :ok = Jobs.work()
    assert %{status: "failed"} = Jobs.get(t.name, job.id)
    assert Versions.get!(v1.id).status == "retiring"
  end

  test "a detection accepted during a deploy runs on the version current at acceptance" do
    t = transducer_fixture()
    stale = t
    {:ok, v2} = Versions.deploy(approved_draft(t))
    job = Jobs.enqueue(stale, %{"x" => 1})
    assert job.version_id == v2.id
  end
end
