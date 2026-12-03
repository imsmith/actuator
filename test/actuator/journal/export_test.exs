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
    assert :ok = Export.verify(events)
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

  test "reordered entries are reported at the first displaced one", %{entries: entries} do
    [a, b | rest] = Export.to_cloudevents(entries)
    # b stands first with its prev taken on trust; a then fails to follow it.
    assert {:error, {:altered, 1, _}} = Export.verify([b, a | rest])
  end

  test "an export that starts mid-chain verifies from its first entry", %{entries: entries} do
    [_ | rest] = Export.to_cloudevents(entries)
    assert :ok = Export.verify(rest)
  end

  test "the mix task reports intact and altered", %{entries: entries} do
    dir = Path.join(System.tmp_dir!(), "actuator-export-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    file = Path.join(dir, "run.json")
    File.write!(file, Jason.encode!(Export.to_cloudevents(entries)))
    assert {:ok, "intact (" <> _} = Mix.Tasks.Actuator.Verify.check(file)
    File.write!(file, String.replace(File.read!(file), "lamp-1", "lamp-9", global: false))
    assert {:error, "altered at entry " <> _} = Mix.Tasks.Actuator.Verify.check(file)
  end
end
