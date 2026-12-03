defmodule Actuator.Jobs.RestoreTest do
  # Req.Test stubs are shared with the instance's task process, so not async.
  use Actuator.DataCase, async: false

  import Actuator.ApiSpecsFixtures
  import Actuator.TransducersFixtures

  alias Actuator.{Jobs, Journal, Principals, Transducers, Versions}
  alias Actuator.Jobs.{Job, Snapshot}
  alias Actuator.Transducers.Action

  @net """
  cpn-spec 1.0
  place inbox -type m:request
  place mid   -type m:request
  place done  -type m:request
  transition set-a {
    in  {inbox r}
    out {mid $r}
  }
  transition set-b {
    in  {mid r}
    out {done $r}
  }
  """

  setup do
    Req.Test.set_req_test_to_shared(%{})
    on_exit(fn -> Req.Test.set_req_test_to_private(%{}) end)
    spec = api_spec_fixture(%{source: lamp_json(), base_url: "http://lamp.test"})
    t = transducer_fixture(%{source: @net, time_budget_ms: 5_000})
    opts = [effect: "tighten", snapshot: "getDevice"]

    {:ok, _} =
      Transducers.bind(
        t,
        "set-a",
        spec,
        "setState",
        %{"id" => "device", "state" => "state"},
        opts
      )

    {:ok, _} =
      Transducers.bind(t, "set-b", spec, "setState", %{"id" => "other", "state" => "state"}, opts)

    {:ok, _} = Principals.create("dana", ["restore"])
    {:ok, _} = Principals.create("alice", ["author", "approve"])
    version = Versions.current(Transducers.get_by_name(t.name))

    %{
      t: t,
      version: version,
      token: %{"device" => "lamp-1", "other" => "lamp-2", "state" => "on"}
    }
  end

  defp lamp(test, version, opts \\ []) do
    put = Keyword.get(opts, :put, fn conn, id -> Req.Test.json(conn, %{"id" => id}) end)

    Req.Test.stub(Action, fn conn ->
      send(test, {conn.method, conn.request_path, conn.body_params})

      case {conn.method, String.split(conn.request_path, "/", trim: true)} do
        {"GET", ["devices", id]} ->
          Req.Test.json(conn, labelled(%{"id" => id, "state" => "off"}, version))

        {"PUT", ["devices", id, "state"]} ->
          put.(conn, id)
      end
    end)
  end

  defp contained(t, token) do
    job = Jobs.enqueue(t, token)
    :ok = Jobs.work()
    %Job{status: "contained"} = Jobs.get(t.name, job.id)
  end

  test "dana restores: before-states written back in reverse order, run ends restored, decision journaled",
       %{t: t, version: v, token: token} do
    lamp(self(), v)
    job = contained(t, token)
    flush()

    assert {:ok, %Job{status: "restored", restored_by: "dana"}} =
             Jobs.restore(job, "dana", "false positive confirmed by the owner")

    assert_received {"PUT", "/devices/lamp-2/state", %{"state" => "off"}}
    assert_received {"PUT", "/devices/lamp-1/state", %{"state" => "off"}}
    refute_received {"PUT", _, _}

    entries = Journal.for_job(job.id)
    topics = Enum.map(entries, & &1.topic)
    assert Enum.count(topics, &(&1 == "action.request")) == 6

    restorations =
      for %{topic: "action.request", event: %{"data" => %{"restoration" => true} = d}} <- entries,
          do: d["path"]

    assert restorations == ["/devices/lamp-2/state", "/devices/lamp-1/state"]

    assert %{event: %{"data" => data}} = Enum.find(entries, &(&1.topic == "run.restored"))

    assert %{
             "by" => "dana",
             "reason" => "false positive confirmed by the owner",
             "reversed" => ["set-b", "set-a"]
           } = data

    assert is_binary(data["at"])
    assert Enum.all?(Snapshot.for_job(job.id), & &1.restored_at)
  end

  test "alice is refused; a reason is required; a restored run cannot be restored again", %{
    t: t,
    version: v,
    token: token
  } do
    lamp(self(), v)
    job = contained(t, token)
    assert {:error, :forbidden} = Jobs.restore(job, "alice", "because")
    assert {:error, :forbidden} = Jobs.restore(job, "nobody", "because")
    assert {:error, :reason_required} = Jobs.restore(job, "dana", "  ")
    stale = job
    assert {:ok, job} = Jobs.restore(job, "dana", "done")
    assert {:error, {:status, "restored"}} = Jobs.restore(job, "dana", "again")
    # a struct read before the restoration does not get a second one through
    assert {:error, {:status, "restored"}} = Jobs.restore(stale, "dana", "again")
    assert Actuator.Journal.status_as_of(job.id, DateTime.utc_now()) == "restored"
    assert {:error, {:status, "restored"}} = Jobs.confirm(t.name, job.id, [])
  end

  test "a failed set-back leaves the run contained and journals what stands", %{
    t: t,
    version: v,
    token: token
  } do
    lamp(self(), v)
    job = contained(t, token)

    lamp(self(), v,
      put: fn conn, id ->
        if id == "lamp-2",
          do: conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"error" => "stuck"}),
          else: Req.Test.json(conn, %{"id" => id})
      end
    )

    assert {:error, {:left_in_effect, [%{"transition" => "set-b"}]}} =
             Jobs.restore(job, "dana", "undo")

    assert %Job{status: "contained"} = Jobs.get(t.name, job.id)

    assert %{
             event: %{
               "data" => %{"by" => "dana", "left_in_effect" => [%{"transition" => "set-b"}]}
             }
           } =
             Enum.find(Journal.for_job(job.id), &(&1.topic == "run.restore_failed"))

    # the decision is on record before any set-back went out
    entries = Journal.for_job(job.id)
    requested = Enum.find_index(entries, &(&1.topic == "run.restore_requested"))

    restoration_requests =
      for {%{topic: "action.request", event: %{"data" => %{"restoration" => true}}}, i} <-
            Enum.with_index(entries),
          do: i

    assert requested < Enum.min(restoration_requests)

    # a retry sends only what still stands (review)
    flush()
    lamp(self(), v)

    assert {:ok, %Job{status: "restored"}} =
             Jobs.restore(Jobs.get(t.name, job.id), "dana", "undo")

    assert_received {"PUT", "/devices/lamp-2/state", %{"state" => "off"}}
    refute_received {"PUT", "/devices/lamp-1/state", _}
  end

  defp flush do
    receive do
      _ -> flush()
    after
      0 -> :ok
    end
  end
end
