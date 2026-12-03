defmodule Actuator.Authoring.SessionTest do
  use ExUnit.Case, async: true
  alias Actuator.Authoring.{Catalog, Session}
  @fixtures Path.expand("../../support/fixtures/catalog", __DIR__)

  @lights """
  # Lights

  When the SOC says a lamp should change, set it.

  ```trigger
  device: device-id
  state: lamp-state
  ```

  ```action set
  fire lamp setState
  id: $device
  ```
  """

  setup do
    %{catalog: Catalog.load(@fixtures)}
  end

  test "the lamp document evaluates clean, with one simulated step, within the budget", %{
    catalog: c
  } do
    p = Session.evaluate(@lights, c)
    assert p.diagnostics == []

    assert [%{transition: "set", request: %{path: "/devices/example-device/state"}}] =
             p.simulation.fired

    assert %ExCpn.Net{} = p.net
    assert p.statement =~ "fire setState on lamp"
    assert p.yang_source =~ "container trigger"
    assert p.elapsed_ms < 1000
  end

  test "an empty document evaluates to the two structural facts", %{catalog: c} do
    p = Session.evaluate("", c)
    assert p.diagnostics == ["no trigger block", "no action blocks"]
  end

  test "an unknown spec still generates the chain", %{catalog: c} do
    p =
      Session.evaluate(
        "# X\n\n```trigger\ndevice: device-id\n```\n\n```action a\nfire nosuch op\nid: $device\n```\n",
        c
      )

    assert %ExCpn.Net{} = p.net
    assert "spec nosuch is not in the catalog" in p.diagnostics
    assert [%{transition: "a", request: nil}] = p.simulation.fired
  end
end
