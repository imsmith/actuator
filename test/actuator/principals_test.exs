defmodule Actuator.PrincipalsTest do
  use Actuator.DataCase, async: false

  import Actuator.TransducersFixtures
  alias Actuator.{Principals, Versions}
  alias Actuator.Versions.Version

  defp draft(author) do
    t = transducer_fixture()
    {:ok, v} = Versions.create_draft(t, %{source: t.source, entry_place: "inbox"}, author)
    v
  end

  test "an author cannot approve their own version" do
    {:ok, _} = Principals.create("alice", ["author", "approve"])
    assert {:error, :own_version} = Versions.approve(draft("alice"), "alice")
  end

  test "approval needs the approve capability and a draft" do
    {:ok, _} = Principals.create("carol", ["author"])
    {:ok, _} = Principals.create("bob", ["approve"])
    v = draft("alice")
    assert {:error, {:forbidden, "carol"}} = Versions.approve(v, "carol")
    assert {:error, {:forbidden, "nobody"}} = Versions.approve(v, "nobody")
    assert {:ok, %Version{status: "approved", approved_by: "bob"}} = Versions.approve(v, "bob")
    assert {:error, :not_draft} = Versions.approve(Versions.get!(v.id), "bob")
  end

  test "capabilities are a Tcl word list" do
    {:ok, p} = Principals.create("dave", ["approve", "restore"])
    assert p.capabilities == "approve restore"
    assert Principals.can?("dave", "restore") and not Principals.can?("dave", "author")
    refute Principals.can?("nobody", "approve")
    assert {:error, %Ecto.Changeset{}} = Principals.create("eve", ["fly"])
  end

  test "system exists with every capability and may approve what it did not author" do
    assert Principals.can?("system", "approve")
    assert {:ok, %Version{approved_by: "system"}} = Versions.approve(draft("alice"), "system")
  end

  test "approval is journaled" do
    {:ok, _} = Principals.create("bob", ["approve"])
    {:ok, v} = Versions.approve(draft("alice"), "bob")
    entries = Repo.all(from e in Actuator.Journal.Entry, where: is_nil(e.job_id))

    assert Enum.any?(
             entries,
             &(&1.topic == "version.approved" and &1.event["data"]["by"] == "bob" and
                 &1.event["data"]["number"] == v.number)
           )
  end
end
