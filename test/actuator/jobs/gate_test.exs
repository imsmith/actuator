defmodule Actuator.Jobs.GateTest do
  # Req.Test stubs are shared with the instance's task process, so not async.
  use Actuator.DataCase, async: false

  import Actuator.ApiSpecsFixtures
  import Actuator.TransducersFixtures

  alias Actuator.{Jobs, Journal, Principals, Transducers, Versions}
  alias Actuator.Jobs.{Gate, Job}
  alias Actuator.Transducers.Action

  @net """
  cpn-spec 1.0
  place inbox -type m:request
  place mid   -type m:request
  place done  -type m:request
  transition first {
    in  {inbox r}
    out {mid $r}
  }
  transition second {
    in  {mid r}
    out {done $r}
  }
  """

  setup do
    Req.Test.set_req_test_to_shared(%{})
    on_exit(fn -> Req.Test.set_req_test_to_private(%{}) end)
    spec = api_spec_fixture(%{source: lamp_json(), base_url: "http://lamp.test"})
    t = transducer_fixture(%{source: @net, time_budget_ms: 2_000, corroboration_n: 2})
    slots_a = %{"id" => "device", "state" => "state"}
    slots_b = %{"id" => "other", "state" => "state"}

    {:ok, _} =
      Transducers.bind(t, "first", spec, "setState", slots_a,
        effect: "tighten",
        snapshot: "getDevice"
      )

    {:ok, _} =
      Transducers.bind(t, "second", spec, "setState", slots_b,
        effect: "relax",
        snapshot: "getDevice"
      )

    {:ok, _} = Principals.create("carol", ["approve_relax"])
    {:ok, _} = Principals.create("alice", ["author", "approve"])
    version = Versions.current(Transducers.get_by_name(t.name))
    test = self()

    Req.Test.stub(Action, fn conn ->
      send(test, {conn.method, conn.request_path, conn.body_params})

      case {conn.method, String.split(conn.request_path, "/", trim: true)} do
        {"GET", ["devices", id]} ->
          Req.Test.json(conn, labelled(%{"id" => id, "state" => "off"}, version))

        {"PUT", ["devices", id, "state"]} ->
          Req.Test.json(conn, %{"id" => id})
      end
    end)

    Phoenix.PubSub.subscribe(Actuator.PubSub, Jobs.topic(t.name))
    %{t: t, token: %{"device" => "lamp-1", "other" => "lamp-2", "state" => "on"}}
  end

  # Starts the run in a task and returns once the relax has paused it.
  defp start_pending(t, token) do
    {job, worker} = start_pending_at(t, token, "second")
    assert_received {"PUT", "/devices/lamp-1/state", %{"state" => "on"}}
    {job, worker}
  end

  defp start_pending_at(t, token, transition) do
    job = Jobs.enqueue(t, token)
    worker = Task.async(fn -> Jobs.work() end)

    assert_receive {:job, _, %Job{status: "pending_approval", pending_transition: ^transition}},
                   2_000

    {job, worker}
  end

  defp finished(worker, t, job) do
    Task.await(worker, 5_000)
    Jobs.get(t.name, job.id)
  end

  test "tightening needs no approval", %{t: t, token: token} do
    second = Enum.find(Transducers.list_bindings(t), &(&1.transition == "second"))
    spec = second.api_spec
    {:ok, _} = Transducers.unbind(second)

    {:ok, _} =
      Transducers.bind(t, "second", spec, "setState", %{"id" => "other", "state" => "state"},
        effect: "tighten",
        snapshot: "getDevice"
      )

    job = Jobs.enqueue(t, token)
    :ok = Jobs.work()
    assert %Job{status: "contained"} = Jobs.get(t.name, job.id)
    refute Enum.any?(Journal.for_job(job.id), &(&1.topic == "run.pending_approval"))
  end

  test "one caller is not corroboration: the relax does not fire, the run expires rejected and first is set back",
       %{t: t, token: token} do
    {job, worker} = start_pending(t, token)
    assert {:ok, %{corroborations: 1, required: 2}} = Jobs.corroborate(t.name, job.id, "sentinel")
    assert {:ok, %{corroborations: 1}} = Jobs.corroborate(t.name, job.id, "sentinel")

    assert {:ok, %Job{relax_approved_by: "carol"}} =
             Jobs.approve_relax(Jobs.get(t.name, job.id), "carol")

    refute Gate.open?(Jobs.get(t.name, job.id))

    job = finished(worker, t, job)
    assert %Job{status: "rejected", code: 403, result: result} = job
    assert result["error"] =~ "time budget"

    assert result["gate"] == %{
             "transition" => "second",
             "corroborations" => 1,
             "required" => 2,
             "approved_by" => "carol"
           }

    assert result["reversed"] == ["first"]
    refute_received {"PUT", "/devices/lamp-2/state", _}
    assert_received {"PUT", "/devices/lamp-1/state", %{"state" => "off"}}

    topics = Enum.map(Journal.for_job(job.id), & &1.topic)

    for t <-
          ~w(run.pending_approval run.corroborated run.relax_approved run.reversal run.terminal),
        do: assert(t in topics)
  end

  test "two callers with different credentials and an approval: the relax fires and the run is contained",
       %{t: t, token: token} do
    {job, worker} = start_pending(t, token)
    assert {:ok, _} = Jobs.corroborate(t.name, job.id, "sentinel")
    assert {:ok, %{corroborations: 2}} = Jobs.corroborate(t.name, job.id, "edr")
    refute Gate.open?(Jobs.get(t.name, job.id))
    assert {:ok, _} = Jobs.approve_relax(Jobs.get(t.name, job.id), "carol")

    job = finished(worker, t, job)
    assert %Job{status: "contained"} = job
    assert_received {"PUT", "/devices/lamp-2/state", %{"state" => "on"}}
    assert Enum.any?(Journal.for_job(job.id), &(&1.topic == "run.gate_opened"))
  end

  test "each relax needs its own corroborations and approval; the gate names the paused transition (review)",
       %{t: t, token: token} do
    first = Enum.find(Transducers.list_bindings(t), &(&1.transition == "first"))
    {:ok, _} = Transducers.unbind(first)

    {:ok, _} =
      Transducers.bind(
        t,
        "first",
        first.api_spec,
        "setState",
        %{"id" => "device", "state" => "state"},
        effect: "relax",
        snapshot: "getDevice"
      )

    {job, worker} = start_pending_at(t, token, "first")
    assert %Job{pending_transition: "first"} = Jobs.get(t.name, job.id)
    assert Jobs.in_flight_action(Jobs.get(t.name, job.id)) == "first"
    {:ok, _} = Jobs.corroborate(t.name, job.id, "a")
    {:ok, _} = Jobs.corroborate(t.name, job.id, "b")
    {:ok, _} = Jobs.approve_relax(Jobs.get(t.name, job.id), "carol")

    assert_receive {:job, _, %Job{status: "pending_approval", pending_transition: "second"}},
                   2_000

    assert_received {"PUT", "/devices/lamp-1/state", _}
    assert %{corroborations: 0, approved_by: nil} = Gate.counts(Jobs.get(t.name, job.id))
    refute_received {"PUT", "/devices/lamp-2/state", _}

    {:ok, _} = Jobs.corroborate(t.name, job.id, "a")
    {:ok, _} = Jobs.corroborate(t.name, job.id, "b")
    {:ok, _} = Jobs.approve_relax(Jobs.get(t.name, job.id), "carol")
    assert %Job{status: "contained"} = finished(worker, t, job)
  end

  test "the snapshot is taken again after the wait, and the stale one is not set back (review)",
       %{t: t, token: token} do
    {job, worker} = start_pending(t, token)
    # lamp-2 changes while the run waits
    test = self()
    version = Versions.current(Transducers.get_by_name(t.name))

    Req.Test.stub(Action, fn conn ->
      send(test, {conn.method, conn.request_path, conn.body_params})

      case {conn.method, String.split(conn.request_path, "/", trim: true)} do
        {"GET", ["devices", id]} ->
          Req.Test.json(conn, labelled(%{"id" => id, "state" => "dim"}, version))

        {"PUT", ["devices", id, "state"]} ->
          Req.Test.json(conn, %{"id" => id})
      end
    end)

    {:ok, _} = Jobs.corroborate(t.name, job.id, "a")
    {:ok, _} = Jobs.corroborate(t.name, job.id, "b")
    {:ok, _} = Jobs.approve_relax(Jobs.get(t.name, job.id), "carol")
    assert %Job{status: "contained"} = finished(worker, t, job)

    seconds =
      job.id |> Actuator.Jobs.Snapshot.all_for_job() |> Enum.filter(&(&1.transition == "second"))

    assert [
             %{refused: false, before: %{"state" => "dim"}},
             %{refused: true, before: %{"state" => "off"}}
           ] = seconds
  end

  test "a relax action built without a deadline fails closed (review)", %{t: t, token: token} do
    v = Versions.current(Transducers.get_by_name(t.name))
    job = Jobs.enqueue(t, token)

    actions =
      Transducers.actions(v, Versions.net(v), %{
        job_id: job.id,
        transducer: t.name,
        label: v.label
      })

    assert {:error, {:gate, :no_deadline}} = actions["second"].("second", %{"r" => token})
    refute_received {"PUT", "/devices/lamp-2/state", _}
  end

  test "approval without approve_relax is refused; corroboration on a run that is not pending is refused",
       %{t: t, token: token} do
    {job, worker} = start_pending(t, token)
    assert {:error, :forbidden} = Jobs.approve_relax(Jobs.get(t.name, job.id), "alice")
    assert {:ok, _} = Jobs.approve_relax(Jobs.get(t.name, job.id), "carol")
    assert {:error, :already_approved} = Jobs.approve_relax(Jobs.get(t.name, job.id), "carol")
    assert {:error, :not_found} = Jobs.corroborate(t.name, 99_999, "x")
    {:ok, _} = Jobs.corroborate(t.name, job.id, "a")
    {:ok, _} = Jobs.corroborate(t.name, job.id, "b")
    job = finished(worker, t, job)
    assert job.status == "contained"
    assert {:error, {:status, "contained"}} = Jobs.corroborate(t.name, job.id, "c")
  end
end
