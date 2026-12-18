defmodule ActuatorWeb.NetDiagram do
  @moduledoc """
  SVG rendering of a net with its current marking, on the design system's
  chrome roles: structure in `text`/`border`/`surface`, the token count in
  `accent`, an enabled transition as an `accent` fill with glow, a bound one
  outlined in `accent` with the operation under its name.
  """
  use Phoenix.Component

  alias Actuator.Transducers.Layout

  attr :id, :string, required: true
  attr :net, ExCpn.Net, required: true
  attr :marking, :map, default: %{}

  attr :live, :boolean,
    default: true,
    doc: "false draws the definition: no counts, the entry place marked"

  attr :entry_place, :string, default: nil
  attr :select, :string, default: nil
  attr :selected, :string, default: nil
  attr :failed, :string, default: nil
  attr :enabled, :list, default: [], doc: "names of transitions enabled under the marking"
  attr :bindings, :map, default: %{}, doc: "transition name => label of the bound operation"

  @doc "Draws places as circles with token counts, transitions as bars, arcs with arrowheads."
  def net(assigns) do
    layout = Layout.compute(assigns.net)

    assigns =
      assigns
      |> assign(:layout, layout)
      |> assign(:places, Enum.map(assigns.net.places, &{&1, layout.nodes[{:place, &1.name}]}))
      |> assign(
        :transitions,
        Enum.map(assigns.net.transitions, &{&1, layout.nodes[{:transition, &1.name}]})
      )

    ~H"""
    <svg
      id={@id}
      viewBox={"0 0 #{@layout.width} #{@layout.height + 16}"}
      class="w-full max-w-4xl"
      style={"max-height: #{@layout.height + 16}px; font-family: var(--font-mono)"}
      role="img"
      aria-label={if @entry_place, do: "Petri net, entry at #{@entry_place}", else: "Petri net"}
    >
      <defs>
        <marker
          id={"#{@id}-arrow"}
          viewBox="0 0 10 10"
          refX="10"
          refY="5"
          markerWidth="7"
          markerHeight="7"
          orient="auto-start-reverse"
        >
          <path d="M 0 0 L 10 5 L 0 10 z" style="fill:var(--muted)" />
        </marker>
      </defs>

      <line
        :for={{from, to, var} <- @layout.edges}
        x1={trim(@layout.nodes[from], @layout.nodes[to], from).x}
        y1={trim(@layout.nodes[from], @layout.nodes[to], from).y}
        x2={trim(@layout.nodes[to], @layout.nodes[from], to).x}
        y2={trim(@layout.nodes[to], @layout.nodes[from], to).y}
        style="stroke:var(--muted)"
        stroke-width="1.5"
        marker-end={"url(##{@id}-arrow)"}
      >
        <title>{var}</title>
      </line>

      <g
        :for={{p, pos} <- @places}
        id={"#{@id}-place-#{p.name}"}
        transform={"translate(#{pos.x},#{pos.y})"}
      >
        <circle
          r="22"
          stroke-width="2"
          style={place_style(tokens(@marking, p.name), p.name == @entry_place)}
        />
        <text
          :if={@live || p.name == @entry_place}
          text-anchor="middle"
          dominant-baseline="central"
          font-size={if @live, do: "16", else: "9"}
          font-weight="700"
          style={count_style(tokens(@marking, p.name))}
        >
          {if @live, do: tokens(@marking, p.name), else: "ENTRY"}
        </text>
        <text y="36" text-anchor="middle" font-size="11" style="fill:var(--text)">{p.name}</text>
        <title>{p.name} : {p.type}</title>
      </g>

      <g
        :for={{t, pos} <- @transitions}
        id={"#{@id}-transition-#{t.name}"}
        phx-click={@select}
        phx-value-step={@select && t.name}
        data-selected={@select && to_string(@selected == t.name)}
        data-failed={@select && to_string(@failed == t.name)}
        transform={"translate(#{pos.x},#{pos.y})"}
      >
        <rect :if={@select} x="-53" y="-32" width="106" height="90" fill="transparent" />
        <rect
          x="-9"
          y="-24"
          width="18"
          height="48"
          rx="2"
          stroke-width="2"
          style={transition_style(t.name in @enabled, Map.has_key?(@bindings, t.name))}
        />
        <text y="38" text-anchor="middle" font-size="11" style="fill:var(--text)">{t.name}</text>
        <text
          :if={@bindings[t.name]}
          y="51"
          text-anchor="middle"
          font-size="10"
          style="fill:var(--accent)"
        >
          ⇄ {@bindings[t.name]}
        </text>
        <title>{t.label}</title>
      </g>
    </svg>
    """
  end

  defp tokens(marking, place), do: length(Map.get(marking, place, []))

  defp place_style(_, true), do: "fill:var(--surface-raised);stroke:var(--accent)"
  defp place_style(0, false), do: "fill:var(--surface);stroke:var(--border)"
  defp place_style(_, false), do: "fill:var(--surface-raised);stroke:var(--text)"

  defp count_style(0), do: "fill:var(--muted)"
  defp count_style(_), do: "fill:var(--accent)"

  defp transition_style(true, _bound),
    do: "fill:var(--accent);stroke:var(--accent);filter:drop-shadow(0 0 6px var(--glow))"

  defp transition_style(false, true), do: "fill:var(--accent-tint);stroke:var(--accent)"
  defp transition_style(false, false), do: "fill:var(--surface);stroke:var(--border)"

  # Shorten an arc so it starts and ends at the node border instead of its centre.
  defp trim(%{x: x1, y: y1}, %{x: x2, y: y2}, {kind, _}) do
    r = if kind == :place, do: 24, else: 26
    d = :math.sqrt(:math.pow(x2 - x1, 2) + :math.pow(y2 - y1, 2))
    if d == 0, do: %{x: x1, y: y1}, else: %{x: x1 + (x2 - x1) * r / d, y: y1 + (y2 - y1) * r / d}
  end
end
