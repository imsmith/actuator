defmodule Actuator.VersionsTest do
  use Actuator.DataCase, async: false

  import Actuator.ApiSpecsFixtures
  import Actuator.TransducersFixtures
  alias Actuator.{Jobs, Transducers, Versions}
  alias Actuator.Transducers.Binding
  alias Actuator.Versions.Version

  test "a transducer's content is version 1 after creation" do
    t = transducer_fixture()
    assert %Version{number: 1, status: "deployed", source: source} = Versions.current(t)
    assert source == t.source
  end

  test "a draft is numbered after the latest and is not current" do
    t = transducer_fixture()
    {:ok, v2} = Versions.create_draft(t, %{source: t.source, entry_place: "inbox"}, "alice")
    assert v2.number == 2 and v2.status == "draft" and v2.author == "alice"
    assert String.starts_with?(v2.label, "p-")
    assert Versions.current(t).number == 1
  end

  test "a job pins the version it was accepted on" do
    t = transducer_fixture()
    job = Jobs.enqueue(t, %{"x" => 1})
    assert job.version_id == Versions.current(t).id
  end

  test "bindings belong to a version" do
    t = transducer_fixture()
    spec = api_spec_fixture()
    v = Versions.current(t)
    {:ok, b} = Transducers.bind(v, "handle", spec, "setState")
    assert b.version_id == v.id and b.transducer_id == t.id
    assert [%Binding{id: id}] = Transducers.list_bindings(v)
    assert id == b.id
  end
end
