defmodule Actuator.JobsTest do
  # Req.Test stubs are shared with the instance's task process, so not async.
  use Actuator.DataCase, async: false

  import Actuator.ApiSpecsFixtures
  import Actuator.TransducersFixtures
  alias Actuator.{Jobs, Transducers}
  alias Actuator.Jobs.Job
  alias Actuator.Transducers.Action

  setup do
    Req.Test.set_req_test_to_shared(%{})
    on_exit(fn -> Req.Test.set_req_test_to_private(%{}) end)
    :ok
  end

  test "enqueue, claim, run: a pass-through net succeeds with the final marking" do
    t = transducer_fixture()
    Phoenix.PubSub.subscribe(Actuator.PubSub, Jobs.topic(t.name))

    %Job{status: "queued"} = job = Jobs.enqueue(t, %{"device" => "lamp-1"})
    assert_receive {:job, _, %Job{status: "queued"}}

    assert %Job{id: id, status: "running"} = Jobs.claim()
    assert id == job.id
    assert Jobs.claim() == nil

    :ok = Jobs.work()
    done = Jobs.get(t.name, job.id)
    assert done.status == "running"

    finished = Jobs.run(done)
    assert %Job{status: "succeeded", code: 200} = finished
    assert finished.result["marking"]["done"] == [%{"device" => "lamp-1"}]
    assert_receive {:job, _, %Job{status: "succeeded"}}
    assert [%Job{id: ^id}] = Jobs.recent(t)
  end

  test "work drains the queue in order and get parses ids" do
    t = transducer_fixture()
    a = Jobs.enqueue(t, %{"n" => 1})
    b = Jobs.enqueue(t, %{"n" => 2})
    :ok = Jobs.work()
    assert Jobs.get(t.name, to_string(a.id)).status == "succeeded"
    assert Jobs.get(t.name, b.id).started_at >= Jobs.get(t.name, a.id).started_at
    assert Jobs.get(t.name, "x") == nil
    assert Jobs.get("other", a.id) == nil
  end

  test "a downstream refusal fails the job with that status and body" do
    spec = api_spec_fixture()
    t = transducer_fixture()
    {:ok, _} = Transducers.bind(t, "handle", spec, "setState")

    Req.Test.stub(Action, fn conn ->
      conn |> Plug.Conn.put_status(409) |> Req.Test.json(%{"error" => "busy"})
    end)

    job = Jobs.enqueue(t, %{"id" => "lamp-1"})
    :ok = Jobs.work()

    assert %Job{status: "failed", code: 409, result: result} = Jobs.get(t.name, job.id)
    assert result == %{"transition" => "handle", "response" => %{"error" => "busy"}}
  end

  test "a transport failure is 502" do
    spec = api_spec_fixture()
    t = transducer_fixture()
    {:ok, _} = Transducers.bind(t, "handle", spec, "setState")
    Req.Test.stub(Action, fn conn -> Req.Test.transport_error(conn, :econnrefused) end)

    job = Jobs.enqueue(t, %{"id" => "lamp-1"})
    :ok = Jobs.work()
    assert %Job{status: "failed", code: 502} = Jobs.get(t.name, job.id)
  end

  test "a downstream timeout is 504" do
    spec = api_spec_fixture()
    t = transducer_fixture()
    {:ok, _} = Transducers.bind(t, "handle", spec, "setState")
    Req.Test.stub(Action, fn conn -> Req.Test.transport_error(conn, :timeout) end)

    job = Jobs.enqueue(t, %{"id" => "lamp-1"})
    :ok = Jobs.work()
    assert %Job{status: "failed", code: 504} = Jobs.get(t.name, job.id)
  end

  test "recover closes jobs left running as interrupted" do
    t = transducer_fixture()
    job = Jobs.enqueue(t, %{"device" => "lamp-1"})
    job |> Ecto.Changeset.change(status: "running") |> Repo.update!()
    assert Jobs.recover() == 1

    assert %Job{status: "failed", result: %{"error" => "interrupted by restart"}} =
             Jobs.get(t.name, job.id)
  end

  test "deleting the transducer deletes its jobs" do
    t = transducer_fixture()
    job = Jobs.enqueue(t, %{})
    {:ok, _} = Transducers.delete_transducer(t)
    assert Jobs.get(t.name, job.id) == nil
  end

  test "an unresolvable secret fails the job with 500 and names the secret only" do
    spec = api_spec_fixture(%{secret_name: "ghost"})
    t = transducer_fixture()
    {:ok, _} = Transducers.bind(t, "handle", spec, "setState")
    job = Jobs.enqueue(t, %{"id" => "lamp-1"})
    :ok = Jobs.work()
    assert %Job{status: "failed", code: 500, result: result} = Jobs.get(t.name, job.id)
    assert result == %{"transition" => "handle", "error" => "secret ghost cannot be resolved"}
  end

  test "a run with a secret never writes it to the journal" do
    spec = api_spec_fixture(%{secret_name: "fw", secret_value: "Bearer s3cret"})
    t = transducer_fixture()
    {:ok, _} = Transducers.bind(t, "handle", spec, "setState")
    Req.Test.stub(Action, fn conn -> Req.Test.json(conn, %{"ok" => true}) end)
    job = Jobs.enqueue(t, %{"id" => "lamp-1"})
    :ok = Jobs.work()
    entries = Actuator.Journal.for_job(job.id)

    assert Enum.map(entries, & &1.topic) == [
             "run.accepted",
             "run.token",
             "action.request",
             "action.response",
             "run.terminal"
           ]

    for e <- entries, do: refute(Jason.encode!(e.event) =~ "s3cret")
  end
end
