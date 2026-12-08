defmodule Actuator.ArtifactsTest do
  use Actuator.DataCase, async: false

  import Actuator.TransducersFixtures, only: [transducer_fixture: 0, verified: 1]

  alias Actuator.{Artifacts, Repo, Transducers, Versions}
  alias Actuator.Authoring.{Catalog, Session}
  alias Actuator.Transducers.Transducer

  @fixtures Path.expand("../support/fixtures/catalog", __DIR__)

  @lights """
  # Lights

  ```trigger
  device: device-id
  state: lamp-state
  ```

  ```action set
  fire lamp setState
  snapshot getDevice
  effect tighten
  id: $device
  state: $state
  ```

  ```scenarios
  every-action-fires
  ```
  """

  setup do
    dir = Path.join(System.tmp_dir!(), "actuator-artifacts-#{System.unique_integer([:positive])}")
    on_exit(fn -> File.rm_rf!(dir) end)
    %{catalog: Catalog.load(@fixtures), dir: dir}
  end

  defp accept_lamp_policy(catalog, opts) do
    p = Session.evaluate(@lights, catalog)
    assert p.diagnostics == []
    Session.accept(p, "lights", catalog, opts)
  end

  test "the corroboration count lives on the version and travels in the manifest (review)" do
    t = transducer_fixture()

    {:ok, v} =
      Actuator.Versions.create_draft(
        t,
        verified(%{source: t.source, entry_place: t.entry_place, corroboration_n: 3}),
        "alice"
      )

    bundle = Artifacts.bundle(v)
    assert bundle["manifest.tcl"] =~ "corroboration 3"
    assert {:ok, loaded} = Artifacts.load(bundle)
    assert loaded.attrs.corroboration_n == 3

    assert {:error, "manifest.tcl: corroboration" <> _} =
             Artifacts.load(
               Map.update!(
                 bundle,
                 "manifest.tcl",
                 &String.replace(&1, "corroboration 3", "corroboration 1")
               )
             )
  end

  test "an accepted version writes its artifacts and the manifest names every item", %{
    catalog: c,
    dir: dir
  } do
    {:ok, v} = accept_lamp_policy(c, author: "alice", artifacts_dir: dir)

    assert Enum.sort(File.ls!(dir)) == [
             "action-model.cpn.tcl",
             "bindings.tcl",
             "data-model",
             "drawings",
             "dry-run.tcl",
             "lineage.json",
             "manifest.tcl",
             "scenario-results.tcl",
             "scenarios",
             "specs"
           ]

    manifest = File.read!(Path.join(dir, "manifest.tcl"))
    assert manifest =~ "transducer lights" and manifest =~ "version #{v.number}"

    assert manifest =~ "label p-" and manifest =~ "author alice" and
             manifest =~ ~r/^spec lamp [0-9a-f]{64}$/m

    assert manifest =~ ~r/^terms lights [0-9a-f]{64}$/m and manifest =~ ~r/^catalog .+ \S+$/m
    assert File.read!(Path.join(dir, "action-model.cpn.tcl")) == v.source

    assert File.read!(Path.join(dir, "bindings.tcl")) =~
             ~r/^set lamp setState tighten getDevice 10000 \{id device state state\}$/m

    assert File.exists?(Path.join(dir, "specs/lamp.json"))
    assert File.exists?(Path.join(dir, "data-model/lights.yang"))
    assert v.manifest == manifest
  end

  test "round trip: artifacts reconstruct the same version in a fresh environment", %{
    catalog: c,
    dir: dir
  } do
    {:ok, v} = accept_lamp_policy(c, author: "alice", artifacts_dir: dir)

    bindings =
      Transducers.list_bindings(v)
      |> Enum.map(
        &{&1.transition, &1.operation_id, &1.slots, &1.effect, &1.snapshot_operation_id}
      )

    original = Artifacts.bundle(v)
    Repo.delete_all(Transducer)
    Repo.delete_all(Actuator.ApiSpecs.ApiSpec)
    Repo.delete_all(Actuator.YangModules.YangModule)

    assert {:ok, loaded} = Artifacts.load(dir)
    assert loaded.diagnostics == [] and loaded.transducer == "lights" and loaded.author == "alice"
    {:ok, v2} = Versions.import(loaded, [])

    assert v2.source == v.source and v2.label == v.label and v2.status == "draft" and
             v2.number == 1

    assert Transducers.list_bindings(v2)
           |> Enum.map(
             &{&1.transition, &1.operation_id, &1.slots, &1.effect, &1.snapshot_operation_id}
           ) == bindings

    assert Map.delete(Artifacts.bundle(v2), "manifest.tcl") ==
             Map.delete(original, "manifest.tcl")

    assert {:ok, from_map} = Artifacts.load(original)
    assert %{from_map | manifest: nil} == %{loaded | manifest: nil}
  end

  test "a hand-edited manifest revision is a diagnostic, not a refusal", %{catalog: c, dir: dir} do
    {:ok, _} = accept_lamp_policy(c, author: "alice", artifacts_dir: dir)
    path = Path.join(dir, "manifest.tcl")
    File.write!(path, Regex.replace(~r/^(spec lamp) [0-9a-f]+$/m, File.read!(path), "\\1 0000"))
    assert {:ok, %{diagnostics: [d]}} = Artifacts.load(dir)
    assert d =~ "spec lamp revision differs"
  end

  test "a missing action model is a refusal", %{catalog: c, dir: dir} do
    {:ok, _} = accept_lamp_policy(c, author: "alice", artifacts_dir: dir)
    File.rm!(Path.join(dir, "action-model.cpn.tcl"))
    assert {:error, msg} = Artifacts.load(dir)
    assert msg =~ "action-model.cpn.tcl"
  end

  test "artifacts include drawings, scenarios and the dry run, and round-trip", %{
    catalog: c,
    dir: dir
  } do
    {:ok, v} = accept_lamp_policy(c, author: "alice", artifacts_dir: dir)
    assert File.exists?(Path.join(dir, "drawings/net.svg"))
    assert File.read!(Path.join(dir, "drawings/context.svg")) =~ ~s(class="enforcement-point")
    assert File.read!(Path.join(dir, "scenarios/lights.feature")) =~ "Scenario:"
    assert File.read!(Path.join(dir, "dry-run.tcl")) =~ "passed yes"
    assert File.read!(Path.join(dir, "manifest.tcl")) =~ ~r/^drawing net [0-9a-f]{64}$/m
    original = Artifacts.bundle(v)
    Repo.delete_all(Transducer)
    Repo.delete_all(Actuator.ApiSpecs.ApiSpec)
    Repo.delete_all(Actuator.YangModules.YangModule)
    {:ok, loaded} = Artifacts.load(dir)
    assert loaded.scenarios =~ "Scenario:" and loaded.dry_run =~ "passed yes"
    {:ok, v2} = Versions.import(loaded, [])
    {:ok, _} = Actuator.Principals.create("bob", ["approve"])
    assert v2.dry_run == v.dry_run and v2.scenarios == v.scenarios

    assert Map.delete(Artifacts.bundle(v2), "manifest.tcl") ==
             Map.delete(original, "manifest.tcl")

    assert {:ok, _} = Versions.approve(v2, "bob")
  end

  test "the drawings on disk are the drawings the version carries and ships", %{
    catalog: c,
    dir: dir
  } do
    {:ok, v} = accept_lamp_policy(c, author: "alice", artifacts_dir: dir)
    on_disk = File.read!(Path.join(dir, "drawings/context.svg"))
    assert on_disk =~ "<symbol"
    assert Artifacts.bundle(v)["drawings/context.svg"] == on_disk
    {:ok, loaded} = Artifacts.load(dir)
    assert loaded.diagnostics == []
    Repo.delete_all(Transducer)
    {:ok, v2} = Versions.import(loaded, [])
    assert Artifacts.bundle(v2)["drawings/context.svg"] == on_disk
    assert v.manifest =~ ~r/^drawing context #{Artifacts.sha256(on_disk)}$/m
  end

  test "a version with author record, policies and rule bundles them, hashes them and loads them back" do
    t = transducer_fixture()

    {:ok, v} =
      Versions.create_draft(
        t,
        verified(%{
          source: t.source,
          entry_place: t.entry_place,
          author_record: "name home\n",
          policies: "O \"s\" ≝ urn:actuator:home#1 ∴ 00000000-0000-4000-8000-000000000000\n",
          rule: "rule home {\n}\n"
        }),
        "alice"
      )

    b = Artifacts.bundle(v)
    assert b["author.tcl"] == "name home\n" and b["rule.anemos"] =~ "rule home"
    assert b["manifest.tcl"] =~ "file rule.anemos "
    assert {:ok, loaded} = Artifacts.load(b)

    assert loaded.attrs.policies =~ "urn:actuator:home#1" and
             loaded.attrs.author_record == "name home\n"

    assert loaded.diagnostics == []

    assert {:ok, %{diagnostics: [d]}} = Artifacts.load(Map.put(b, "rule.anemos", "changed"))
    assert d =~ "rule.anemos"
  end

  test "a version without them bundles without them" do
    t = transducer_fixture()

    {:ok, v} =
      Versions.create_draft(t, verified(%{source: t.source, entry_place: t.entry_place}), "alice")

    b = Artifacts.bundle(v)
    refute Map.has_key?(b, "author.tcl")
    refute b["manifest.tcl"] =~ "file "
  end
end
