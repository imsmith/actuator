defmodule Actuator.Jobs.ReversalTest do
  # Req.Test stubs are shared with the instance's task process, so not async.
  use Actuator.DataCase, async: false

  import Actuator.ApiSpecsFixtures
  import Actuator.TransducersFixtures
  alias Actuator.{Jobs, Transducers}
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

    %{t: t, token: %{"device" => "lamp-ok", "other" => "lamp-bad", "state" => "on"}}
  end

  # A lamp server: GET answers off, PUT on lamp-ok succeeds, PUT on lamp-bad answers `bad`.
  defp lamp(test, opts \\ []) do
    bad =
      Keyword.get(opts, :bad, fn conn ->
        conn |> Plug.Conn.put_status(503) |> Req.Test.json(%{"error" => "stuck"})
      end)

    before =
      Keyword.get(opts, :before, fn id -> labelled(%{"id" => id, "state" => "off"}, version()) end)

    ok_put =
      Keyword.get(opts, :ok_put, fn conn, id ->
        Req.Test.json(conn, %{"id" => id, "state" => conn.body_params["state"]})
      end)

    Req.Test.stub(Action, fn conn ->
      send(test, {conn.method, conn.request_path, conn.body_params})

      case {conn.method, String.split(conn.request_path, "/", trim: true)} do
        {"GET", ["devices", id]} -> Req.Test.json(conn, before.(id))
        {"PUT", ["devices", "lamp-bad", "state"]} -> bad.(conn)
        {"PUT", ["devices", id, "state"]} -> ok_put.(conn, id)
      end
    end)
  end

  # The one version in this test's database; its label is what a target in scope carries.
  defp version do
    import Ecto.Query
    Actuator.Repo.one!(from v in Actuator.Versions.Version, order_by: [desc: v.id], limit: 1)
  end

  defp run(t, token) do
    job = Jobs.enqueue(t, token)
    :ok = Jobs.work()
    Jobs.get(t.name, job.id)
  end

  test "both succeed: two snapshots, no reversal", %{t: t, token: token} do
    lamp(self())
    job = run(t, %{token | "other" => "lamp-ok2"})
    assert %Job{status: "succeeded"} = job

    assert [
             %Snapshot{transition: "set-b", before: %{"state" => "off"}},
             %Snapshot{transition: "set-a"}
           ] = Snapshot.for_job(job.id)

    refute_received {"PUT", _, %{"state" => "off"}}
  end

  test "the second fails and the first is set back from its snapshot", %{t: t, token: token} do
    lamp(self())
    job = run(t, token)
    # lamp-bad answers 503 to the set-back too, so set-b stays in effect and the job is failed.
    assert %Job{status: "failed", code: 503, result: result} = job
    assert result["reversed"] == ["set-a"]
    assert result["transition"] == "set-b"
    assert [%{"transition" => "set-b"}] = result["left_in_effect"]
    assert_received {"PUT", "/devices/lamp-ok/state", %{"state" => "on"}}
    assert_received {"PUT", "/devices/lamp-ok/state", %{"state" => "off"}}
    assert Enum.find(Snapshot.for_job(job.id), &(&1.transition == "set-a")).restored_at
  end

  test "a reversal that fails leaves the action in effect and the job failed", %{
    t: t,
    token: token
  } do
    test = self()
    puts = :counters.new(1, [])

    lamp(test,
      ok_put: fn conn, id ->
        :counters.add(puts, 1, 1)

        if :counters.get(puts, 1) > 1,
          do: conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{}),
          else: Req.Test.json(conn, %{"id" => id})
      end
    )

    job = run(t, token)
    assert %Job{status: "failed", code: 503, result: result} = job

    assert Enum.any?(
             result["left_in_effect"],
             &match?(%{"transition" => "set-a", "before" => %{"state" => "off"}}, &1)
           )

    assert Enum.find(Snapshot.for_job(job.id), &(&1.transition == "set-a")).restore_error
  end

  test "a transport error after the snapshot still reverses, that action included", %{
    t: t,
    token: token
  } do
    calls = :counters.new(1, [])

    lamp(self(),
      bad: fn conn ->
        :counters.add(calls, 1, 1)
        # The change is lost in transit once; the set-back gets through.
        if :counters.get(calls, 1) == 1,
          do: Req.Test.transport_error(conn, :econnrefused),
          else: Req.Test.json(conn, %{})
      end
    )

    job = run(t, token)
    assert %Job{status: "reversed", code: 502, result: result} = job
    assert result["reversed"] == ["set-b", "set-a"]
    assert_received {"PUT", "/devices/lamp-bad/state", %{"state" => "off"}}
    assert_received {"PUT", "/devices/lamp-ok/state", %{"state" => "off"}}
  end

  test "the time budget expires mid-run and completed actions are reversed", %{t: t, token: token} do
    {:ok, t} = Transducers.update_transducer(t, %{time_budget_ms: 300})

    lamp(self(),
      bad: fn conn ->
        Process.sleep(1_500)
        Req.Test.json(conn, %{})
      end
    )

    job = run(t, token)
    assert %Job{status: "reversed", code: 504, result: result} = job
    assert result["error"] =~ "time budget"
    # The action in flight when the budget expired may have landed, so it is set back too.
    assert result["reversed"] == ["set-b", "set-a"]
  end

  test "a snapshot without the body slot leaves that action in effect with the slot named", %{
    t: t,
    token: token
  } do
    lamp(self(),
      before: fn id -> labelled(%{"id" => id}, version()) end,
      bad: fn conn -> conn |> Plug.Conn.put_status(409) |> Req.Test.json(%{}) end
    )

    job = run(t, token)
    assert %Job{status: "failed", result: result} = job
    assert [%{"transition" => "set-a", "error" => err}] = result["left_in_effect"]
    assert err =~ "state"
  end

  test "a snapshot that fails fails the job before the change is sent", %{t: t, token: token} do
    test = self()

    Req.Test.stub(Action, fn conn ->
      send(test, {conn.method, conn.request_path})
      conn |> Plug.Conn.put_status(500) |> Req.Test.json(%{"error" => "read failed"})
    end)

    job = run(t, token)
    assert %Job{status: "failed", code: 500, result: %{"transition" => "set-a"}} = job
    refute_received {"PUT", _}
  end

  describe "review fixes" do
    test "a 4xx refusal is not in effect: its snapshot is kept as refused and not set back", %{
      t: t,
      token: token
    } do
      lamp(self(),
        bad: fn conn ->
          conn |> Plug.Conn.put_status(409) |> Req.Test.json(%{"error" => "busy"})
        end
      )

      job = run(t, token)
      assert %Job{status: "reversed", code: 409, result: %{"reversed" => ["set-a"]}} = job
      refute_received {"PUT", "/devices/lamp-bad/state", %{"state" => "off"}}
      assert Enum.any?(Snapshot.all_for_job(job.id), &(&1.transition == "set-b" and &1.refused))
      assert Enum.map(Snapshot.for_job(job.id), & &1.transition) == ["set-a"]
    end

    test "a 5xx may have landed: that action is set back too", %{t: t, token: token} do
      calls = :counters.new(1, [])

      lamp(self(),
        bad: fn conn ->
          :counters.add(calls, 1, 1)

          if :counters.get(calls, 1) == 1,
            do: conn |> Plug.Conn.put_status(502) |> Req.Test.json(%{}),
            else: Req.Test.json(conn, %{})
        end
      )

      job = run(t, token)

      assert %Job{status: "reversed", code: 502, result: %{"reversed" => ["set-b", "set-a"]}} =
               job

      assert_received {"PUT", "/devices/lamp-bad/state", %{"state" => "off"}}
    end

    test "the before-state never overrides a path value" do
      spec = api_spec_fixture(%{source: lamp_json(), base_url: "http://lamp.test"})
      t = transducer_fixture(%{source: @net})
      opts = [effect: "tighten", snapshot: "getDevice"]

      {:ok, _} =
        Transducers.bind(t, "set-a", spec, "setState", %{"id" => "id", "state" => "state"}, opts)

      {:ok, _} =
        Transducers.bind(
          t,
          "set-b",
          spec,
          "setState",
          %{"id" => "other", "state" => "state"},
          opts
        )

      lamp(self(),
        before: fn id ->
          labelled(%{"id" => "/subscriptions/x/lamps/#{id}", "state" => "off"}, version())
        end,
        bad: fn conn -> conn |> Plug.Conn.put_status(409) |> Req.Test.json(%{}) end
      )

      job = run(t, %{"id" => "lamp-ok", "other" => "lamp-bad", "state" => "on"})
      assert %Job{status: "reversed"} = job
      assert_received {"PUT", "/devices/lamp-ok/state", %{"state" => "off"}}
    end

    test "a change operation with a body but no body slots cannot be set back", %{token: token} do
      lazy =
        api_spec_fixture(%{
          source: Actuator.ApiSpecsFixtures.lazy_lamp_json(),
          base_url: "http://lazy.test"
        })

      t = transducer_fixture(%{source: @net})
      opts = [effect: "tighten", snapshot: "getDevice"]
      {:ok, _} = Transducers.bind(t, "set-a", lazy, "setState", %{"id" => "device"}, opts)
      {:ok, _} = Transducers.bind(t, "set-b", lazy, "setState", %{"id" => "other"}, opts)
      lamp(self(), bad: fn conn -> conn |> Plug.Conn.put_status(409) |> Req.Test.json(%{}) end)
      job = run(t, token)

      assert %Job{
               status: "failed",
               result: %{"left_in_effect" => [%{"transition" => "set-a", "error" => err}]}
             } = job

      assert err =~ "no body slots"
    end
  end

  describe "journal" do
    alias Actuator.Journal

    test "a successful tighten run journals every event in order, with no secret", %{
      t: t,
      token: token
    } do
      lamp(self())
      job = run(t, %{token | "other" => "lamp-ok2"})
      topics = job.id |> Journal.for_job() |> Enum.map(& &1.topic)

      assert topics == [
               "run.accepted",
               "run.token",
               "action.request",
               "action.response",
               "action.snapshot",
               "action.request",
               "action.response",
               "action.request",
               "action.response",
               "action.snapshot",
               "action.request",
               "action.response",
               "run.terminal"
             ]

      for e <- Journal.for_job(job.id), do: refute(Jason.encode!(e.event) =~ "authorization")
    end

    test "a reversal journals the set-back requests and the reversal summary", %{
      t: t,
      token: token
    } do
      lamp(self(), bad: fn conn -> conn |> Plug.Conn.put_status(409) |> Req.Test.json(%{}) end)
      job = run(t, token)
      entries = Journal.for_job(job.id)

      assert Enum.any?(
               entries,
               &(&1.topic == "run.reversal" and &1.event["data"]["reversed"] == ["set-a"])
             )

      assert Enum.any?(
               entries,
               &(&1.topic == "action.request" and &1.event["data"]["reversal"] == true)
             )

      assert List.last(entries).topic == "run.terminal"
    end

    test "a journal write failure mid-run fails the run without sending more", %{
      t: t,
      token: token
    } do
      lamp(self())
      job = Jobs.enqueue(t, %{token | "other" => "lamp-ok2"})
      Actuator.Repo.query!("DROP TABLE journal")
      :ok = Jobs.work()
      assert %Job{status: "failed", result: %{"error" => err}} = Jobs.get(t.name, job.id)
      assert err =~ "journal"
      refute_received {"PUT", _, _}
    end
  end
end
