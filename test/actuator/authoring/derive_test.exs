defmodule Actuator.Authoring.DeriveTest do
  use ExUnit.Case, async: true
  alias Actuator.Authoring.{Catalog, Derive, Document, Template}
  @fixtures Path.expand("../../support/fixtures/catalog", __DIR__)

  @lights """
  # Lights

  When the SOC says a lamp should change, set it.

  ```trigger
  device: device-id
  state: lamp-state
  ```

  ```term lamp-state
  type enumeration { enum on; enum off; }
  ```

  ```action set
  fire lamp setState
  id: $device
  ```
  """

  setup do
    %{catalog: Catalog.load(@fixtures), doc: Document.parse(@lights)}
  end

  test "resolve_actions yields a template with the state slot auto-bound", %{catalog: c, doc: d} do
    [{%Document.Action{name: "set"}, %Template{operation: "setState"}, bindings, nil}] =
      Derive.resolve_actions(d, c)

    assert bindings == %{"id" => "device", "state" => "state"}
  end

  test "a use action expands from the catalog", %{catalog: c} do
    d =
      Document.parse(
        "# X\n\n```trigger\ndevice: device-id\nstate: lamp-state\n```\n\n```action set\nuse lamp-set-state\n```\n"
      )

    [{_, %Template{operation: "setState"}, bindings, _}] = Derive.resolve_actions(d, c)
    assert bindings == %{"id" => "device", "state" => "state"}
  end

  test "terms come from the document first, then the catalog", %{catalog: c, doc: d} do
    terms = Derive.terms(d, c)
    assert terms["lamp-state"] == "type enumeration { enum on; enum off; }"
    assert terms["device-id"] =~ "type string"
    assert Map.keys(terms) |> Enum.sort() == ["device-id", "lamp-state"]
  end

  test "yang parses and declares the trigger container", %{catalog: c, doc: d} do
    src = Derive.yang(d, Derive.terms(d, c))
    assert {:ok, m} = ExYang.parse(src)
    assert m.name == "lights" and m.prefix == "lights"
    assert "trigger" in Actuator.YangModules.YangModule.node_names(m)
    assert Enum.map(m.typedefs, & &1.name) |> Enum.sort() == ["device-id", "lamp-state"]
  end

  test "net is a validated chain from inbox to done", %{catalog: c, doc: d} do
    src = Derive.net(d, Derive.resolve_actions(d, c))
    assert {:ok, net} = ExCpn.parse(src)
    assert {:ok, _} = ExCpn.validate(net)
    assert Enum.map(net.transitions, & &1.name) == ["set"]
    assert ExCpn.Net.place_names(net) == ["inbox", "done"]
    assert net.imports == ["lights"]
  end

  test "statement restates the policy", %{catalog: c, doc: d} do
    s = Derive.statement(d, Derive.resolve_actions(d, c))
    assert s =~ "When the SOC says a lamp should change, set it."
    assert s =~ "fire setState on lamp with id = $device, state = $state"
  end

  test "sample picks the first enum and an example string", %{catalog: c, doc: d} do
    assert Derive.sample(d, Derive.terms(d, c)) == %{
             "device" => "example-device",
             "state" => "on"
           }
  end

  test "sample reads a quoted enum from a catalog term", %{catalog: c} do
    d = Document.parse("# X\n\n```trigger\nstate: lamp-state\n```\n")
    assert Derive.sample(d, Derive.terms(d, c)) == %{"state" => "on"}
  end

  test "a clean document has no diagnostics", %{catalog: c, doc: d} do
    assert Derive.diagnostics(d, c, Derive.resolve_actions(d, c)) == []
  end

  test "diagnostics for the fixed cases", %{catalog: c} do
    diag = fn md ->
      d = Document.parse(md)
      Derive.diagnostics(d, c, Derive.resolve_actions(d, c))
    end

    trig = "```trigger\ndevice: device-id\nstate: lamp-state\n```\n"

    assert "spec nosuch is not in the catalog" in diag.(
             "# X\n\n#{trig}\n```action a\nfire nosuch op\n```\n"
           )

    assert "operation nope is not in lamp" in diag.(
             "# X\n\n#{trig}\n```action a\nfire lamp nope\n```\n"
           )

    assert "catalog action gone is not in the catalog" in diag.(
             "# X\n\n#{trig}\n```action a\nuse gone\n```\n"
           )

    assert "trigger field extra is not used by any action" in diag.(
             "# X\n\n```trigger\ndevice: device-id\nstate: lamp-state\nextra: device-id\n```\n\n```action a\nfire lamp setState\nid: $device\n```\n"
           )

    assert "action set appears twice" in diag.(
             "# X\n\n#{trig}\n```action set\nfire lamp setState\nid: $device\n```\n\n```action set\nfire lamp setState\nid: $device\n```\n"
           )

    assert "action inbox is a reserved place name" in diag.(
             "# X\n\n#{trig}\n```action inbox\nfire lamp setState\nid: $device\n```\n"
           )

    assert "slot id of a has no binding" in diag.(
             "# X\n\n#{trig}\n```action a\nfire lamp setState\nid: $nothing\n```\n"
           )

    assert "term ghost is not in the catalog or the document" in diag.(
             "# X\n\n```trigger\ndevice: ghost\nstate: lamp-state\n```\n\n```action a\nfire lamp setState\nid: $device\n```\n"
           )

    assert diag.("# X\n") == ["no trigger block", "no action blocks"]
  end

  describe "review fixes" do
    setup %{catalog: c} do
      diag = fn md ->
        d = Document.parse(md)
        Derive.diagnostics(d, c, Derive.resolve_actions(d, c))
      end

      %{diag: diag}
    end

    test "a slot with no binding at all is a diagnostic", %{diag: diag} do
      assert "slot state of a has no binding" in diag.(
               "# X\n\n```trigger\ndevice: device-id\n```\n\n```action a\nfire lamp setState\nid: $device\n```\n"
             )
    end

    test "a slot the operation does not have is a diagnostic", %{diag: diag} do
      md =
        "# X\n\n```trigger\ndevice: device-id\nstate: lamp-state\n```\n\n```action a\nfire lamp setState\nid: $device\ncolour: $state\n```\n"

      assert "slot colour is not in setState" in diag.(md)
    end

    test "duplicate action names never duplicate transitions and later actions survive", %{
      catalog: c
    } do
      md =
        "# X\n\n```trigger\ndevice: device-id\nstate: lamp-state\n```\n\n```action a\nfire lamp setState\nid: $device\n```\n\n```action a\nfire lamp setState\nid: $device\n```\n\n```action b\nfire lamp getDevice\nid: $device\n```\n"

      d = Document.parse(md)
      {:ok, net} = ExCpn.parse(Derive.net(d, Derive.resolve_actions(d, c)))
      names = Enum.map(net.transitions, & &1.name)
      assert names == Enum.uniq(names)
      assert "b" in names
    end

    test "parse problems are rendered as messages, not inspected structs", %{diag: diag} do
      md =
        "# X\n\n```trigger\ndevice: bad\n```\n\n```term bad\ntype nonsense {\n```\n\n```action a\nfire lamp getDevice\nid: $device\n```\n"

      for line <- diag.(md), do: refute(line =~ "%ExYang" or line =~ "{:error")
    end

    test "a catalog action whose text does not parse is a diagnostic", %{diag: diag} do
      assert "catalog action broken needs a first line fire SPEC OPERATION or use CATALOG_ACTION" in diag.(
               "# X\n\n```trigger\ndevice: device-id\n```\n\n```action a\nuse broken\n```\n"
             )
    end
  end

  describe "snapshot and effect" do
    setup %{catalog: c} do
      diag = fn md ->
        d = Document.parse(md)
        Derive.diagnostics(d, c, Derive.resolve_actions(d, c))
      end

      %{diag: diag}
    end

    @trig "```trigger\ndevice: device-id\nstate: lamp-state\n```\n"

    test "a tighten action without a snapshot is a diagnostic", %{diag: diag} do
      assert "action set changes configuration without a snapshot" in diag.(
               "# X\n\n#{@trig}\n```action set\nfire lamp setState\neffect tighten\nid: $device\n```\n"
             )
    end

    test "a snapshot operation not in the spec is a diagnostic", %{diag: diag} do
      assert "snapshot operation nope is not in lamp" in diag.(
               "# X\n\n#{@trig}\n```action set\nfire lamp setState\nsnapshot nope\neffect tighten\nid: $device\n```\n"
             )
    end

    test "a bad effect word is a diagnostic", %{diag: diag} do
      assert "effect sideways is not tighten, relax or observe" in diag.(
               "# X\n\n#{@trig}\n```action set\nfire lamp setState\neffect sideways\nid: $device\n```\n"
             )
    end

    test "resolve_actions carries the snapshot template and the statement names it", %{catalog: c} do
      d =
        Document.parse(
          "# X\n\n#{@trig}\n```action set\nfire lamp setState\nsnapshot getDevice\neffect tighten\nid: $device\n```\n"
        )

      resolved = Derive.resolve_actions(d, c)

      assert [{_, %Template{operation: "setState"}, _, %Template{operation: "getDevice"}}] =
               resolved

      assert Derive.statement(d, resolved) =~
               "snapshot with getDevice, then fire setState on lamp"

      assert Derive.diagnostics(d, c, resolved) == []
    end

    test "a use action from the catalog carries its snapshot and effect", %{catalog: c} do
      d = Document.parse("# X\n\n#{@trig}\n```action set\nuse lamp-set-state\n```\n")

      assert [{%Document.Action{effect: "tighten", snapshot: "getDevice"}, _, _, %Template{}}] =
               Derive.resolve_actions(d, c)
    end
  end

  test "a snapshot operation that is not a read is a diagnostic", %{catalog: c} do
    d =
      Document.parse(
        "# X\n\n```trigger\ndevice: device-id\nstate: lamp-state\n```\n\n```action set\nfire lamp setState\nsnapshot setState\neffect tighten\nid: $device\n```\n"
      )

    assert "snapshot operation setState is not a read" in Derive.diagnostics(
             d,
             c,
             Derive.resolve_actions(d, c)
           )
  end

  test "scenarios compose inline blocks and catalog features; an unknown stem is a diagnostic" do
    c = Catalog.load(@fixtures)

    doc =
      Document.parse(
        "# X\n\n```trigger\ndevice: device-id\n```\n\n```action a\nfire lamp getDevice\nid: $device\n```\n\n```scenario Mine\nWhen the version runs\nThen a fires\n```\n\n```scenarios\nevery-action-fires\nnope\n```\n"
      )

    assert [%{name: "Mine"}, %{name: "Every action fires on the sample detection"}] =
             Derive.scenarios(doc, c)

    resolved = Derive.resolve_actions(doc, c)
    assert "scenarios: no catalog feature named nope" in Derive.diagnostics(doc, c, resolved)
  end

  test "a scenario block holding a Scenario: line is a diagnostic, not a silent drop" do
    c = Catalog.load(@fixtures)

    doc =
      Document.parse(
        "# X\n\n```trigger\ndevice: device-id\n```\n\n```action a\nfire lamp getDevice\nid: $device\n```\n\n```scenario Mine\nScenario: T\nWhen the version runs\n```\n"
      )

    assert Enum.any?(
             Derive.diagnostics(doc, c, Derive.resolve_actions(doc, c)),
             &(&1 =~ "scenario Mine" and &1 =~ "one scenario")
           )
  end
end
