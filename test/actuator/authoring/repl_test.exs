defmodule Actuator.Authoring.ReplTest do
  use ExUnit.Case, async: true

  alias Actuator.Authoring.{Catalog, Loop, Record}

  setup do
    {:ok, rec, []} = Record.decode(File.read!("priv/authoring/demo/home.tcl"))
    %{loop: Loop.new(rec, Catalog.load("catalog"))}
  end

  test "api: /t/garage renames the package; field and drop declare and remove a leaf", %{loop: l} do
    l2 = Loop.prompt(l, "api", "/t/garage")
    assert l2.record.name == "garage" and l2.buffers["cpn"] =~ "yang import garage"
    l3 = Loop.prompt(l2, "api", "field detection-id string mandatory")
    assert l3.buffers["model:garage"] =~ "leaf detection-id { type string; mandatory true; }"
    assert l3.buffers["inbound-spec"] =~ "detection-id"
    l4 = Loop.prompt(l3, "api", "drop detection-id")
    refute l4.buffers["model:garage"] =~ "detection-id"
  end

  test "model: namespace and import", %{loop: l} do
    l2 = Loop.prompt(l, "model:avx-common", "namespace AVIATRIX")
    assert l2.record.namespaces == %{"avx-common" => "AVIATRIX"}
    l3 = Loop.prompt(l2, "model:home", "import openconfig-bfd")

    assert "openconfig-bfd" in l3.record.imports and
             l3.buffers["model:openconfig-bfd"] =~ "module openconfig-bfd"

    l4 = Loop.prompt(l3, "model:home", "import nope")
    assert hd(l4.bus).text =~ "nope"
  end

  test "ide: target switches the outbound spec; an unknown prompt is a bus line", %{loop: l} do
    l2 = Loop.prompt(l, "ide", "target lamp")
    assert l2.record.target == "lamp"
    l3 = Loop.prompt(l, "ide", "frobnicate")
    assert hd(l3.bus).text =~ "frobnicate"
  end

  test "action: a transition added at the prompt rides in the record and the net", %{loop: l} do
    l2 = Loop.prompt(l, "action", "transition audit { in {done r} out {done $r} }")
    assert hd(l2.record.transitions) =~ "transition audit"
    assert l2.buffers["cpn"] =~ "transition audit {"
    # a cycle in an authored net ends the simulation instead of hanging it
    refute l2.projection.dry_run.passed?
  end
end
