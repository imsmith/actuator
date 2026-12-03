defmodule Actuator.Jobs.RecoverTest do
  use Actuator.DataCase, async: false

  import Actuator.ApiSpecsFixtures
  import Actuator.TransducersFixtures
  alias Actuator.{Jobs, Journal, Repo, Transducers}
  alias Actuator.Jobs.{Job, Snapshot}
  alias Actuator.Transducers.Action
  alias Actuator.Versions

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

  defp interrupted(t, spec, with_snapshot?, status \\ "running") do
    job = Jobs.enqueue(t, %{"device" => "lamp-2", "state" => "on"})

    job =
      job
      |> Ecto.Changeset.change(status: status, started_at: DateTime.utc_now(:second))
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

  test "a run paused at a relax when the node restarts is set back and ends reversed (review)", %{
    t: t,
    spec: spec
  } do
    test = self()

    Req.Test.stub(Action, fn conn ->
      send(test, {conn.method, conn.request_path, conn.body_params})
      Req.Test.json(conn, %{})
    end)

    job = interrupted(t, spec, true, "pending_approval")
    v = Actuator.Versions.get!(job.version_id)
    assert :not_retiring = Actuator.Versions.retire_if_quiescent(v.id)
    Repo.update!(Ecto.Changeset.change(v, status: "retiring"))
    assert :busy = Actuator.Versions.retire_if_quiescent(v.id)

    assert Jobs.recover() == 1
    assert %Job{status: "reversed"} = Jobs.get(t.name, job.id)
    assert_received {"PUT", "/devices/lamp-2/state", %{"state" => "off"}}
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

  test "recovery with the journal down still closes the job", %{t: t, spec: spec} do
    Req.Test.stub(Action, fn conn -> Req.Test.json(conn, %{}) end)
    job = interrupted(t, spec, true)
    Repo.query!("DROP TABLE journal")
    assert Jobs.recover() == 1
    assert %Job{status: "failed", code: 500, result: result} = Jobs.get(t.name, job.id)
    assert result["error"] =~ "interrupted by restart"
    # The set-back itself is refused unjournaled; the operator sees what stands.
    assert result["reversed"] == []
    assert [%{"transition" => "handle", "error" => why}] = result["left_in_effect"]
    assert why =~ "journal unavailable"
    assert result["journal_error"] =~ "journal"
  end

  test "a journal failure after a snapshot closes the job and names what is left in effect", %{
    t: t
  } do
    test = self()

    Req.Test.stub(Action, fn conn ->
      case {conn.method, conn.request_path} do
        {"GET", _} ->
          Req.Test.json(
            conn,
            labelled(%{"id" => "lamp-2", "state" => "off"}, Versions.current(t))
          )

        {"PUT", _} ->
          send(test, {:put, conn.body_params})
          Repo.query!("DROP TABLE journal")
          Plug.Conn.send_resp(conn, 500, "boom")
      end
    end)

    job = Jobs.enqueue(t, %{"device" => "lamp-2", "state" => "on"})
    :ok = Jobs.work()
    assert_received {:put, %{"state" => "on"}}
    # No action goes out unjournaled, the set-back included (PRD PR-09); the
    # operator is told what is still in effect and why.
    refute_received {:put, %{"state" => "off"}}
    assert %Job{status: "failed", result: result} = Jobs.get(t.name, job.id)
    assert result["reversed"] == []
    assert [%{"transition" => "handle", "error" => why}] = result["left_in_effect"]
    assert why =~ "journal unavailable"
    assert result["journal_error"] =~ "journal"
  end
end
