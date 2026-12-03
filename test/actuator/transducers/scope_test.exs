defmodule Actuator.Transducers.ScopeTest do
  # Req.Test stubs are shared with the instance's task process, so not async.
  use Actuator.DataCase, async: false

  import Actuator.ApiSpecsFixtures
  import Actuator.TransducersFixtures

  alias Actuator.{Jobs, Journal, Transducers, Versions}
  alias Actuator.Jobs.{Job, Snapshot}
  alias Actuator.Transducers.{Action, Scope}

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

  test "the label is found in AWS tag lists, Kubernetes label maps, and as a bare value" do
    assert Scope.carries?(
             %{
               "Tags" => [
                 %{"Key" => "owner", "Value" => "x"},
                 %{"Key" => "p-abc", "Value" => "1"}
               ]
             },
             "p-abc"
           )

    assert Scope.carries?(%{"metadata" => %{"labels" => %{"actuator" => "p-abc"}}}, "p-abc")
    assert Scope.carries?(%{"labels" => ["p-abc"]}, "p-abc")
    refute Scope.carries?(%{"labels" => ["p-abd"]}, "p-abc")
    refute Scope.carries?("p-abc", "p-abd")
    refute Scope.carries?(nil, "p-abc")
  end

  describe "a run" do
    setup do
      Req.Test.set_req_test_to_shared(%{})
      on_exit(fn -> Req.Test.set_req_test_to_private(%{}) end)
      spec = api_spec_fixture(%{source: lamp_json(), base_url: "http://lamp.test"})
      t = transducer_fixture(%{source: @net, time_budget_ms: 5_000})
      opts = [effect: "tighten", snapshot: "getDevice"]
      slots_a = %{"id" => "device", "state" => "state"}
      slots_b = %{"id" => "other", "state" => "state"}
      {:ok, _} = Transducers.bind(t, "set-a", spec, "setState", slots_a, opts)
      {:ok, _} = Transducers.bind(t, "set-b", spec, "setState", slots_b, opts)
      version = Versions.current(Transducers.get_by_name(t.name))

      %{
        t: t,
        version: version,
        token: %{"device" => "lamp-1", "other" => "lamp-2", "state" => "on"}
      }
    end

    # lamp-1 carries the label; lamp-2 does not.
    defp lamp(test, version) do
      Req.Test.stub(Action, fn conn ->
        send(test, {conn.method, conn.request_path, conn.body_params})

        case {conn.method, String.split(conn.request_path, "/", trim: true)} do
          {"GET", ["devices", "lamp-1"]} ->
            Req.Test.json(conn, labelled(%{"id" => "lamp-1", "state" => "off"}, version))

          {"GET", ["devices", id]} ->
            Req.Test.json(conn, %{"id" => id, "state" => "off"})

          {"PUT", ["devices", id, "state"]} ->
            Req.Test.json(conn, %{"id" => id, "state" => conn.body_params["state"]})
        end
      end)
    end

    defp run(t, token) do
      job = Jobs.enqueue(t, token)
      :ok = Jobs.work()
      Jobs.get(t.name, job.id)
    end

    test "a change whose target lacks the label is not sent; the run reverses; the refusal is journaled",
         %{t: t, version: version, token: token} do
      lamp(self(), version)
      job = run(t, token)

      refute_received {"PUT", "/devices/lamp-2/state", _}
      assert_received {"PUT", "/devices/lamp-1/state", %{"state" => "on"}}
      assert_received {"PUT", "/devices/lamp-1/state", %{"state" => "off"}}

      assert %Job{status: "reversed", code: 500, result: result} = job
      assert result["error"] == "target does not carry policy label #{version.label}"
      assert result["reversed"] == ["set-a"]

      assert Enum.any?(
               Journal.for_job(job.id),
               &(&1.topic == "action.refused" and &1.event["data"]["reason"] == "scope" and
                   &1.event["data"]["label"] == version.label)
             )

      assert %Snapshot{refused: true} =
               Enum.find(Snapshot.all_for_job(job.id), &(&1.transition == "set-b"))
    end

    test "labelled targets are changed", %{t: t, version: version, token: token} do
      lamp(self(), version)
      job = run(t, %{token | "other" => "lamp-1"})
      assert %Job{status: "contained"} = job
      assert_received {"PUT", "/devices/lamp-1/state", %{"state" => "on"}}
    end
  end
end
