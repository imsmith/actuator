defmodule Actuator.Journal.ExportTest do
  use Actuator.DataCase, async: false

  import Actuator.ApiSpecsFixtures
  import Actuator.TransducersFixtures
  alias Actuator.{Jobs, Journal, Transducers}
  alias Actuator.Journal.Export
  alias Actuator.Transducers.Action

  setup do
    Req.Test.set_req_test_to_shared(%{})
    on_exit(fn -> Req.Test.set_req_test_to_private(%{}) end)

    spec =
      api_spec_fixture(%{
        source: lamp_json(),
        base_url: "http://lamp.test",
        secret_name: "fw",
        secret_value: "Bearer s3cret"
      })

    t = transducer_fixture()

    {:ok, _} =
      Transducers.bind(t, "handle", spec, "setState", %{"id" => "id", "state" => "state"})

    Req.Test.stub(Action, fn conn -> Req.Test.json(conn, %{"ok" => true}) end)
    job = Jobs.enqueue(t, %{"id" => "lamp-1", "state" => "on"})
    :ok = Jobs.work()
    %{job: Jobs.get(t.name, job.id), entries: Journal.for_job(job.id)}
  end

  test "an export verifies and carries the request without credentials", %{entries: entries} do
    events = Export.to_cloudevents(entries)
    assert {:ok, %{entries: n, gaps: 0}} = Export.verify(events)
    assert n == length(events)
    assert Enum.all?(events, &(&1["specversion"] == "1.0"))
    req = Enum.find(events, &(&1["type"] == "org.actuator.action.request"))
    assert req["data"]["method"] == "put" and req["data"]["path"] == "/devices/lamp-1/state"
    json = Jason.encode!(events)
    refute json =~ "authorization" or json =~ "s3cret"
  end

  test "a changed value is reported at its index", %{entries: entries} do
    events = Export.to_cloudevents(entries)
    tampered = List.update_at(events, 2, &put_in(&1, ["data", "x"], 1))
    assert {:error, {:altered, 2, _}} = Export.verify(tampered)
  end

  test "reordered entries are reported", %{entries: entries} do
    [a, b, c | rest] = Export.to_cloudevents(entries)
    # b stands first with its prev taken on trust; a's prev is outside the file,
    # which alone could be a gap; c's prev names b, an exported entry that is
    # not the one before it, so the file is out of order.
    assert {:error, {:altered, 2, _}} = Export.verify([b, a, c | rest])
    # A duplicated entry names a prev that is already linked.
    assert {:error, {:altered, 2, _}} = Export.verify([a, b, b, c | rest])
  end

  test "an export that starts mid-chain verifies from its first entry", %{entries: entries} do
    [_ | rest] = Export.to_cloudevents(entries)
    assert {:ok, %{gaps: 0}} = Export.verify(rest)
  end

  test "a job interleaved with another run verifies with gaps", %{job: job} do
    t2 = transducer_fixture(%{name: "other-run"})
    other = Jobs.enqueue(t2, %{"id" => "lamp-3", "state" => "on"})
    {:ok, _} = Jobs.confirm(job.transducer, job.id)
    assert length(Journal.for_job(other.id)) > 0
    events = job.id |> Journal.for_job() |> Export.to_cloudevents()
    assert {:ok, %{gaps: 1}} = Export.verify(events)
    assert {:ok, "intact (" <> rest} = verify_file(events)
    assert rest =~ "1 gap"
  end

  test "the mix task reports intact and altered", %{entries: entries} do
    events = Export.to_cloudevents(entries)
    assert {:ok, msg} = verify_file(events)
    assert msg =~ "intact (#{length(events)} entries" and msg =~ "trust"

    tampered =
      Jason.decode!(String.replace(Jason.encode!(events), "lamp-1", "lamp-9", global: false))

    assert {:error, "altered at entry " <> _} = verify_file(tampered)
  end

  defp verify_file(events) do
    dir = Path.join(System.tmp_dir!(), "actuator-export-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    file = Path.join(dir, "run.json")
    File.write!(file, Jason.encode!(events))
    Mix.Tasks.Actuator.Verify.check(file)
  end
end
