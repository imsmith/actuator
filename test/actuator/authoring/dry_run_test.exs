defmodule Actuator.Authoring.DryRunTest do
  use ExUnit.Case, async: true
  alias Actuator.Authoring.{Catalog, DryRun, Session, Simulate}
  @fixtures Path.expand("../../support/fixtures/catalog", __DIR__)

  @two_lamps """
  # Two lamps

  ```trigger
  device: device-id
  other: device-id
  state: lamp-state
  ```

  ```action first
  fire lamp setState
  snapshot getDevice
  effect tighten
  id: $device
  ```

  ```action second
  fire lamp setState
  snapshot getDevice
  effect tighten
  id: $other
  ```
  """

  # The observe action comes first, so nothing has changed when it fails.
  @with_observe String.replace(
                  @two_lamps,
                  "```action first",
                  "```action look\nfire lamp getDevice\nid: $device\n```\n\n```action first"
                )

  setup do
    c = Catalog.load(@fixtures)
    %{p: Session.evaluate(@two_lamps, c), c: c}
  end

  test "a nominal dry run fires every action and sends nothing", %{p: p} do
    r = Simulate.run(p.net, p.templates, p.sample)
    assert r.outcome == :contained and Enum.map(r.fired, & &1.transition) == ["first", "second"]
    assert Enum.all?(r.fired, &(&1.status == 200))
    assert r.failed == nil and r.reversed == [] and r.left_in_effect == []
  end

  test "failing the second action reverses the first", %{p: p} do
    r = Simulate.run(p.net, p.templates, p.sample, fail: "second")
    assert r.outcome == :reversed and r.failed == "second" and r.reversed == ["first"]
    assert Enum.find(r.fired, &(&1.transition == "second")).status == 409
    assert Enum.map(r.fired, & &1.transition) == ["first", "second"]
  end

  test "a declared response replaces the stand-in", %{p: p} do
    r =
      Simulate.run(p.net, p.templates, p.sample,
        responses: %{{"lamp", "setState"} => {503, %{"error" => "down"}}}
      )

    # A 5xx after the snapshot sets the action itself back, as the runtime does.
    assert r.outcome == :reversed and r.failed == "first" and r.reversed == ["first"]
    assert hd(r.fired).response == %{"error" => "down"} and hd(r.fired).status == 503
  end

  test "failing an observe action reverses nothing and the run fails", %{c: c} do
    p = Session.evaluate(@with_observe, c)
    r = Simulate.run(p.net, p.templates, p.sample, fail: "look")
    assert r.outcome == :failed and r.failed == "look" and r.reversed == []
  end

  test "an unfilled slot fails the dry run and is named", %{c: c} do
    p =
      Session.evaluate(
        String.replace(
          @two_lamps,
          "id: $device\n```\n\n```action second",
          "id: $device\nstate: $nothing\n```\n\n```action second"
        ),
        c
      )

    record = DryRun.record(p)
    refute record.passed?
    assert ["action first: slot state is unbound"] = record.reasons
    assert record.nominal.outcome == :failed
  end

  test "the record has a preview per change action and round-trips through Tcl", %{p: p} do
    record = DryRun.record(p)
    assert record.passed? and Map.keys(record.previews) |> Enum.sort() == ["first", "second"]
    assert record.previews["second"].reversed == ["first"]
    text = DryRun.encode(record)
    assert text =~ ~r/^passed yes$/m
    assert text =~ ~r/^fired first PUT \/devices\/example-device\/state 200$/m
    assert text =~ ~r/^preview second reversed \{first\} left \{\}$/m
    assert {:ok, %{passed?: true}} = DryRun.decode(text)

    assert {:ok, %{passed?: false}} =
             DryRun.decode("passed no\nreason {action first: slot state is unbound}\n")

    assert {:error, _} = DryRun.decode("")
  end

  test "a 5xx on a change sets that change back too, as the runtime does", %{p: p} do
    r = Simulate.run(p.net, p.templates, p.sample, responses: %{"first" => {503, %{}}})
    assert r.outcome == :reversed and r.reversed == ["first"]
    r2 = Simulate.run(p.net, p.templates, p.sample, responses: %{"second" => {503, %{}}})
    assert r2.reversed == ["second", "first"]
    r3 = Simulate.run(p.net, p.templates, p.sample, responses: %{"second" => {409, %{}}})
    assert r3.reversed == ["first"]
  end
end
