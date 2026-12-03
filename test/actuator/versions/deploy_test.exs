defmodule Actuator.Versions.DeployTest do
  use Actuator.DataCase, async: false

  import Actuator.TransducersFixtures
  alias Actuator.{Jobs, Journal, Repo, Transducers, Versions}

  setup do
    {:ok, _} = Actuator.Principals.create("bob", ["approve"])
    :ok
  end

  defp approved_draft(t, author \\ "alice") do
    {:ok, v} = Versions.create_draft(t, %{source: other_source(), entry_place: "inbox"}, author)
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
    assert Jobs.get(t.name, old_job.id).status == "succeeded"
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
    {:ok, v2} = Versions.create_draft(t, %{source: t.source, entry_place: "inbox"}, "alice")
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
end
