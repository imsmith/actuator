defmodule Actuator.DrawingsTest do
  use ExUnit.Case, async: true

  alias Actuator.Authoring.{Catalog, Session}
  alias Actuator.Drawings

  @fixtures Path.expand("../support/fixtures/catalog", __DIR__)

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

  @plus_dns @two_lamps <>
              "\n```action sinkhole\nfire dns sinkhole\nsnapshot getZone\neffect tighten\nzone: $device\nsinkhole: $state\n```\n"

  defp count(svg, needle), do: svg |> String.split(needle) |> length() |> Kernel.-(1)

  setup do
    %{c: Catalog.load(@fixtures)}
  end

  test "the context map shows one enforcement point per spec and follows the session", %{c: c} do
    p = Session.evaluate(@two_lamps, c)
    assert p.context_map =~ "<svg" and count(p.context_map, ~s|class="enforcement-point"|) == 1
    assert p.context_map =~ "lamp.test" or p.context_map =~ "localhost:4100"
    p2 = Session.evaluate(@plus_dns, c)
    assert count(p2.context_map, ~s|class="enforcement-point"|) == 2 and p2.context_map =~ "dns"
    assert count(p2.context_map, ~s|class="action"|) == 3
  end

  test "a session with no spec draws the caller and the transducer only", %{c: c} do
    p = Session.evaluate("# Nothing\n\n```trigger\ndevice: device-id\n```\n", c)
    assert p.context_map =~ ~s|class="caller"| and p.context_map =~ ~s|class="transducer"|
    assert count(p.context_map, ~s|class="enforcement-point"|) == 0
  end

  test "ten enforcement points do not overlap" do
    ten =
      for i <- 1..10, do: %{name: "ep#{i}", base_url: "http://ep#{i}.test", actions: ["a#{i}"]}

    svg =
      Drawings.context_svg(%{
        transducer: "t",
        callers: ["caller"],
        enforcement_points: ten,
        symbols: %{}
      })

    ys =
      Regex.scan(~r/<g class="enforcement-point"[^>]*transform="translate\(\d+,(\d+)\)"/, svg)
      |> Enum.map(&String.to_integer(List.last(&1)))

    assert length(ys) == 10 and ys == Enum.sort(ys)
    assert ys |> Enum.chunk_every(2, 1, :discard) |> Enum.all?(fn [a, b] -> b - a >= 60 end)
  end

  test "the net drawing is a standalone svg with its colours declared", %{c: c} do
    p = Session.evaluate(@two_lamps, c)
    svg = Drawings.net_svg(p.net, %{"first" => "lamp setState"})
    assert String.starts_with?(svg, "<svg") and String.ends_with?(svg, "</svg>")
    assert svg =~ "--accent" and svg =~ "first"
    refute svg =~ "<script"
  end

  test "a catalog symbol is inlined for a matching spec", %{c: c} do
    p = Session.evaluate(@two_lamps, c)
    assert p.context_map =~ ~s|<symbol id="symbol-lamp"|
    assert p.context_map =~ ~s|<use href="#symbol-lamp"|
  end

  test "a symbol that escapes its element or carries handlers is refused by the catalog" do
    bad = ~s|<symbol viewBox="0 0 1 1"></symbol></defs><image href="x" onerror="alert(1)"/><defs>|
    assert {:error, _} = Actuator.Authoring.Catalog.sanitize_symbol(bad)

    assert {:error, _} =
             Actuator.Authoring.Catalog.sanitize_symbol(
               ~s|<symbol onload="x"><path d="M0 0"/></symbol>|
             )

    assert {:error, _} =
             Actuator.Authoring.Catalog.sanitize_symbol(~s|<symbol><SCRIPT>1</SCRIPT></symbol>|)

    assert {:error, _} =
             Actuator.Authoring.Catalog.sanitize_symbol(~s|<symbol><a href="x"/></symbol>|)

    assert {:ok, clean} =
             Actuator.Authoring.Catalog.sanitize_symbol(
               ~s|<symbol viewBox="0 0 40 40"><path d="M0 0" fill="none"/><circle cx="1" cy="1" r="1"/></symbol>|
             )

    assert clean =~ "<path" and clean =~ "<circle" and String.starts_with?(clean, "<symbol")
  end

  test "stems and names are escaped in the context map" do
    svg =
      Drawings.context_svg(%{
        transducer: ~s|t"><script>|,
        callers: ["caller"],
        enforcement_points: [%{name: ~s|a"b|, base_url: nil, actions: ["x<y"]}],
        symbols: %{~s|a"b| => "<symbol></symbol>"}
      })

    refute svg =~ "<script>" or svg =~ ~s|id="symbol-a"b"|
    assert svg =~ "x&lt;y"
  end

  test "every box of ten lies inside the viewBox" do
    ten = for i <- 1..10, do: %{name: "ep#{i}", base_url: nil, actions: []}

    svg =
      Drawings.context_svg(%{
        transducer: "t",
        callers: ["caller"],
        enforcement_points: ten,
        symbols: %{}
      })

    [_, h] = Regex.run(~r/viewBox="0 0 800 (\d+)"/, svg)

    ys =
      Regex.scan(~r/transform="translate\(\d+,(\d+)\)"/, svg)
      |> Enum.map(&String.to_integer(List.last(&1)))

    assert Enum.max(ys) + 44 <= String.to_integer(h)
  end
end
