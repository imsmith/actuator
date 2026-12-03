defmodule Actuator.Drawings do
  @moduledoc """
  Drawings as SVG strings (PRD PR-18, NFR-07): the net in its standard
  graphical form, from the same component the pages use, and a context map
  placing the transducer between its callers and its enforcement points.
  Both are regenerated with the session and written among the artifacts.
  Standalone files declare the design system's colour roles themselves.
  """

  @style "<style>svg{--text:#1b1f23;--muted:#6b7280;--accent:#0a66c2;--border:#9ca3af;--surface:#ffffff;--font-mono:ui-monospace,monospace;font-family:var(--font-mono)}</style>"

  @type enforcement_point :: %{
          name: String.t(),
          base_url: String.t() | nil,
          actions: [String.t()]
        }
  @type context :: %{
          transducer: String.t(),
          callers: [String.t()],
          enforcement_points: [enforcement_point],
          symbols: %{String.t() => String.t()}
        }

  @doc "The net as a standalone SVG, bound transitions labelled."
  @spec net_svg(ExCpn.Net.t(), %{String.t() => String.t()}) :: String.t()
  def net_svg(%ExCpn.Net{} = net, bindings) when is_map(bindings) do
    svg =
      %{net: net, bindings: bindings}
      |> net_component()
      |> Phoenix.HTML.Safe.to_iodata()
      |> IO.iodata_to_binary()
      |> only_svg()

    inject_style(svg)
  end

  # Dev renders HEEx with annotation comments around the component; the file holds the element only.
  defp only_svg(rendered) do
    case Regex.run(~r/<svg.*<\/svg>/s, rendered) do
      [svg] -> svg
      nil -> String.trim(rendered)
    end
  end

  # A HEEx call gives the component the change tracking it expects.
  defp net_component(assigns) do
    import Phoenix.Component, only: [sigil_H: 2]

    ~H"""
    <ActuatorWeb.NetDiagram.net id="net" net={@net} bindings={@bindings} />
    """
  end

  @box_w 160
  @box_h 44
  @gap 60
  @col_x [40, 320, 600]

  @doc """
  The context map: callers left, the transducer centre, one box per
  enforcement point right, one labelled arrow per action. A symbol from
  `symbols[name]` (a `<symbol>` element) is inlined above a box's label.
  """
  @spec context_svg(context) :: String.t()
  def context_svg(%{
        transducer: name,
        callers: callers,
        enforcement_points: points,
        symbols: symbols
      }) do
    rows = Enum.max([length(callers), length(points), 1])
    height = row_y(rows) + @box_h
    [cx, tx, px] = @col_x
    ty = row_y(div(rows - 1, 2))

    defs =
      for {stem, symbol} <- Enum.sort(symbols),
          stem in (["caller"] ++ Enum.map(points, & &1.name)),
          into: "",
          do:
            String.replace(symbol, "<symbol", ~s|<symbol id="symbol-#{escape(stem)}"|,
              global: false
            )

    caller_boxes =
      callers
      |> Enum.with_index()
      |> Enum.map_join("\n", fn {c, i} ->
        box("caller", cx, row_y(i), c, nil, symbols, "caller")
      end)

    point_boxes =
      points
      |> Enum.with_index()
      |> Enum.map_join("\n", fn {p, i} ->
        box("enforcement-point", px, row_y(i), p.name, host(p.base_url), symbols, p.name)
      end)

    caller_arrows =
      callers
      |> Enum.with_index()
      |> Enum.map_join("\n", fn {_, i} ->
        arrow(
          cx + @box_w,
          row_y(i) + div(@box_h, 2),
          tx,
          ty + div(@box_h, 2),
          "detection",
          "trigger"
        )
      end)

    action_arrows =
      points
      |> Enum.with_index()
      |> Enum.flat_map(fn {p, i} ->
        n = length(p.actions)

        p.actions
        |> Enum.with_index()
        |> Enum.map(fn {a, j} ->
          offset = (j - (n - 1) / 2) * 10

          arrow(
            tx + @box_w,
            ty + div(@box_h, 2) + round(offset),
            px,
            row_y(i) + div(@box_h, 2) + round(offset),
            a,
            "action"
          )
        end)
      end)
      |> Enum.join("\n")

    ~s|<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 800 #{height}" role="img" aria-label="Context map of #{escape(name)}">| <>
      @style <>
      ~s|<defs><marker id="ctx-arrow" viewBox="0 0 10 10" refX="10" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse"><path d="M 0 0 L 10 5 L 0 10 z" style="fill:var(--muted)"/></marker>#{defs}</defs>| <>
      caller_boxes <>
      "\n" <>
      box("transducer", tx, ty, name, "actuator", symbols, nil) <>
      "\n" <>
      point_boxes <>
      "\n" <>
      caller_arrows <>
      "\n" <>
      action_arrows <>
      "</svg>"
  end

  @row @box_h + @gap - 28
  defp row_y(i), do: 40 + i * @row

  defp box(class, x, y, label, sub, symbols, symbol_stem) do
    use_symbol =
      if symbol_stem && Map.has_key?(symbols, symbol_stem),
        do:
          ~s|<use href="#symbol-#{escape(symbol_stem)}" x="#{@box_w - 36}" y="4" width="32" height="32" style="color:var(--accent)"/>|,
        else: ""

    sub_text =
      if sub,
        do:
          ~s|<text x="12" y="36" font-size="10" style="fill:var(--muted)">#{escape(sub)}</text>|,
        else: ""

    ~s|<g class="#{class}" transform="translate(#{x},#{y})"><rect width="#{@box_w}" height="#{@box_h}" rx="4" style="fill:var(--surface);stroke:var(--border)" stroke-width="1.5"/>| <>
      ~s|<text x="12" y="20" font-size="13" font-weight="700" style="fill:var(--text)">#{escape(label)}</text>| <>
      sub_text <> use_symbol <> "</g>"
  end

  defp arrow(x1, y1, x2, y2, label, class) do
    mx = div(x1 + x2, 2)
    my = div(y1 + y2, 2) - 4

    ~s|<g class="#{class}"><line x1="#{x1}" y1="#{y1}" x2="#{x2}" y2="#{y2}" style="stroke:var(--muted)" stroke-width="1.5" marker-end="url(#ctx-arrow)"/>| <>
      ~s|<text x="#{mx}" y="#{my}" text-anchor="middle" font-size="10" style="fill:var(--accent)">#{escape(label)}</text></g>|
  end

  defp host(nil), do: nil

  defp host(url) do
    case URI.parse(url) do
      %URI{host: h, port: p} when is_binary(h) -> if p in [nil, 80, 443], do: h, else: "#{h}:#{p}"
      _ -> url
    end
  end

  defp inject_style("<svg" <> _ = svg) do
    [head, tail] = String.split(svg, ">", parts: 2)
    head <> ~s| xmlns="http://www.w3.org/2000/svg">| <> @style <> tail
  end

  defp escape(text),
    do: text |> to_string() |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
end
