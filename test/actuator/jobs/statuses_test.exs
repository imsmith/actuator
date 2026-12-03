defmodule Actuator.Jobs.StatusesTest do
  use Actuator.DataCase, async: false

  import Actuator.TransducersFixtures

  alias Actuator.Jobs
  alias Actuator.Jobs.Job

  test "the lifecycle is the PRD's vocabulary" do
    assert Job.statuses() ==
             ~w(queued running pending_approval contained reversed failed rejected restored)
  end

  test "a run that completes is contained, counts as such, and only then confirms" do
    Req.Test.set_req_test_to_shared(%{})
    on_exit(fn -> Req.Test.set_req_test_to_private(%{}) end)
    Req.Test.stub(Actuator.Transducers.Action, fn conn -> Req.Test.json(conn, %{}) end)

    t = transducer_fixture()
    job = Jobs.enqueue(t, %{"x" => 1})
    :ok = Jobs.work()
    assert %Job{status: "contained"} = Jobs.get(t.name, job.id)
    assert %{counts: counts, unconfirmed_contained: 1} = Jobs.Mttc.report(t)
    assert counts["contained"] == 1
    assert Enum.sort(Map.keys(counts)) == Enum.sort(Job.statuses())
    assert {:ok, %Job{status: "contained"}} = Jobs.confirm(t.name, job.id, [])
  end
end
