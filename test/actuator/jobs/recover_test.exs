defmodule Actuator.Jobs.RecoverTest do
  use Actuator.DataCase, async: false

  import Actuator.ApiSpecsFixtures
  import Actuator.TransducersFixtures
  alias Actuator.{Jobs, Journal, Repo, Transducers}
  alias Actuator.Jobs.{Job, Snapshot}
  alias Actuator.Transducers.Action

  setup do
    Req.Test.set_req_test_to_shared(%{})
    on_exit(fn -> Req.Test.set_req_test_to_private(%{}) end)
    spec = api_spec_fixture(%{source: lamp_json(), base_url: "http://lamp.test"})
    t = transducer_fixture()

    {:ok, _} =
      Transducers.bind(t, "handle", spec, "setState", %{"id" => "device", "state" => "state"},
        effect: "tighten",
        snapshot: "getDevice"
      )

    %{t: t, spec: spec}
  end

  defp interrupted(t, spec, with_snapshot?) do
    job = Jobs.enqueue(t, %{"device" => "lamp-2", "state" => "on"})

    job =
      job
      |> Ecto.Changeset.change(status: "running", started_at: DateTime.utc_now(:second))
      |> Repo.update!()

    if with_snapshot? do
      {:ok, _} =
        Snapshot.record(%{
          job_id: job.id,
          transition: "handle",
          api_spec_id: spec.id,
          operation_id: "setState",
          slots: "id device state state",
          token: job.token,
          before: %{"id" => "lamp-2", "state" => "off"}
        })
    end

    job
  end

  test "an interrupted run with a snapshot is set back and ends reversed", %{t: t, spec: spec} do
    test = self()

    Req.Test.stub(Action, fn conn ->
      send(test, {conn.method, conn.request_path, conn.body_params})
      Req.Test.json(conn, %{})
    end)

    job = interrupted(t, spec, true)
    assert Jobs.recover() == 1
    assert %Job{status: "reversed", code: 500, result: result} = Jobs.get(t.name, job.id)
    assert result["error"] =~ "interrupted by restart"
    assert result["reversed"] == ["handle"]
    assert_received {"PUT", "/devices/lamp-2/state", %{"state" => "off"}}
    topics = job.id |> Journal.for_job() |> Enum.map(& &1.topic)

    assert Enum.find_index(topics, &(&1 == "run.recovered")) <
             Enum.find_index(topics, &(&1 == "run.reversal"))
  end

  test "an interrupted run without snapshots ends failed and sends nothing", %{t: t, spec: spec} do
    test = self()

    Req.Test.stub(Action, fn conn ->
      send(test, :sent)
      Req.Test.json(conn, %{})
    end)

    job = interrupted(t, spec, false)
    assert Jobs.recover() == 1

    assert %Job{status: "failed", result: %{"error" => "interrupted by restart"}} =
             Jobs.get(t.name, job.id)

    refute_received :sent
  end

  test "a failed set-back leaves the action in effect", %{t: t, spec: spec} do
    Req.Test.stub(Action, fn conn -> conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{}) end)
    job = interrupted(t, spec, true)
    assert Jobs.recover() == 1

    assert %Job{status: "failed", result: %{"left_in_effect" => [%{"transition" => "handle"}]}} =
             Jobs.get(t.name, job.id)
  end

  test "queued jobs are untouched", %{t: t} do
    job = Jobs.enqueue(t, %{"device" => "lamp-1", "state" => "on"})
    assert Jobs.recover() == 0
    assert %Job{status: "queued"} = Jobs.get(t.name, job.id)
  end
end
