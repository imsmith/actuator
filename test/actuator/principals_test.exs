defmodule Actuator.PrincipalsTest do
  use Actuator.DataCase, async: false

  import Actuator.TransducersFixtures
  alias Actuator.{Principals, Versions}
  alias Actuator.Versions.Version

  defp draft(author) do
    t = transducer_fixture()

    {:ok, v} =
      Versions.create_draft(t, verified(%{source: t.source, entry_place: "inbox"}), author)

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

  test "system holds author and approve only: restore and approve_relax are never default (review)" do
    assert Principals.can?("system", "approve")
    refute Principals.can?("system", "restore")
    refute Principals.can?("system", "approve_relax")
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

  test "approval needs the dry run and scenario records unless system authored it" do
    {:ok, _} = Principals.create("bob", ["approve"])
    t = transducer_fixture()
    {:ok, bare} = Versions.create_draft(t, %{source: t.source, entry_place: "inbox"}, "alice")
    assert {:error, {:unverified, [_ | _]}} = Versions.approve(bare, "bob")
    {:ok, legacy} = Versions.create_draft(t, %{source: t.source, entry_place: "inbox"}, "system")
    assert {:ok, _} = Versions.approve(legacy, "bob")

    {:ok, v} =
      Versions.create_draft(
        t,
        %{
          source: t.source,
          entry_place: "inbox",
          dry_run: "passed yes\n",
          scenarios: "Feature: x\n",
          scenario_results: "scenario {A} passed {}\nscenario {B} failed {second did not fire}\n"
        },
        "alice"
      )

    assert {:error, {:unverified, ["scenario B failed: second did not fire"]}} =
             Versions.approve(v, "bob")
  end

  test "approval is refused when a change has no snapshot" do
    {:ok, _} = Principals.create("bob", ["approve"])

    spec =
      Actuator.ApiSpecsFixtures.api_spec_fixture(%{source: Actuator.ApiSpecsFixtures.lamp_json()})

    v = draft("system")

    {:ok, b} =
      Actuator.Transducers.bind(v, "handle", spec, "setState", %{},
        effect: "tighten",
        snapshot: "getDevice"
      )

    Repo.query!("UPDATE bindings SET snapshot_operation_id = NULL WHERE id = ?", [b.id])
    assert {:error, {:no_snapshot, "handle"}} = Versions.approve(v, "bob")
  end

  test "approval needs at least one passed scenario and refuses unreadable results" do
    {:ok, _} = Principals.create("bob", ["approve"])
    t = transducer_fixture()

    base = %{
      source: t.source,
      entry_place: "inbox",
      dry_run: "passed yes\n",
      scenarios: "Feature: x\n"
    }

    {:ok, none} = Versions.create_draft(t, Map.put(base, :scenario_results, ""), "alice")
    assert {:error, {:unverified, [_ | _]}} = Versions.approve(none, "bob")

    {:ok, odd} =
      Versions.create_draft(
        t,
        Map.put(base, :scenario_results, "scenario {x} y {z} failed {boom}\n"),
        "alice"
      )

    assert {:error, {:unverified, [_ | _]}} = Versions.approve(odd, "bob")
  end
end
