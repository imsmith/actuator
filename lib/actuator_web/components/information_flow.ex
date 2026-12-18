defmodule ActuatorWeb.InformationFlow do
  @moduledoc "Sankey view of the policy's bound request slots. Each binding contributes one unit."
  use Phoenix.Component

  @colors ~w(#59d9f8 #ad94ff #51e6b1 #ffbb72 #ff81a1 #89afff)

  attr :templates, :list, required: true

  def diagram(assigns) do
    links =
      for {action, template, bindings, _} <- assigns.templates,
          template != nil,
          slot <- template.slots,
          field = bindings[slot.name],
          do: {field, action.name, "#{template.spec} · #{template.operation}", slot.name}

    columns = for i <- 0..2, do: Enum.map(links, &elem(&1, i)) |> Enum.frequencies()
    count = max(length(links), 1)
    rows = Enum.max(Enum.map(columns, &map_size/1))
    unit = max(6, min(23, div(154, count)))
    height = max(155, count * unit + rows * 19)

    nodes =
      for col <- columns do
        gap = (height - count * unit) / max(map_size(col), 1)

        {nodes, _} =
          Enum.map_reduce(Enum.sort(col), 38 + gap / 2, fn {key, n}, y ->
            {{key, %{y: y, h: n * unit, count: n}}, y + n * unit + gap}
          end)

        Map.new(nodes)
      end

    colors =
      nodes
      |> hd()
      |> Map.keys()
      |> Enum.sort()
      |> Enum.with_index()
      |> Map.new(fn {name, i} -> {name, Enum.at(@colors, rem(i, length(@colors)))} end)

    {ribbons, _} =
      Enum.map_reduce(Enum.sort(links), %{}, fn link, offsets ->
        {ys, offsets} =
          Enum.map_reduce(0..2, offsets, fn i, acc ->
            k = elem(link, i)
            y = Map.fetch!(Enum.at(nodes, i), k).y + Map.get(acc, {i, k}, 0)
            {y + unit / 2, Map.update(acc, {i, k}, unit, &(&1 + unit))}
          end)

        [a, b, c] = ys
        {from, via, to, slot} = link

        {%{
           color: colors[from],
           label: "#{from} → #{via} → #{to} / #{slot}",
           d: "M 204 #{a} C 350 #{a} 346 #{b} 490 #{b} H 504 C 640 #{b} 650 #{c} 786 #{c}"
         }, offsets}
      end)

    assigns =
      assign(assigns,
        nodes: nodes,
        ribbons: ribbons,
        height: height + 52,
        unit: unit,
        colors: colors
      )

    ~H"""
    <div class="flow-view">
      <p :if={@ribbons == []}>
        No bound inputs yet. Map a trigger field to an operation to show its path.
      </p>
      <svg
        :if={@ribbons != []}
        id="binding-sankey"
        style={"min-height: #{max(180, @height - 65)}px"}
        viewBox={"0 0 1080 #{@height}"}
        role="img"
        aria-label="Input fields through policy actions to remote operations. Width counts bindings."
      >
        <text
          :for={{x, title} <- [{20, "INPUT / CONSTANT"}, {469, "ACTION"}, {808, "REMOTE OPERATION"}]}
          x={x}
          y="20"
          class="flow-head"
        >
          {title}
        </text>
        <path
          :for={ribbon <- @ribbons}
          class="ribbon"
          d={ribbon.d}
          fill="none"
          stroke={ribbon.color}
          stroke-width={@unit - 1}
        >
          <title>{ribbon.label}</title>
        </path>
        <g :for={{column, i} <- Enum.with_index(@nodes)}>
          <g :for={{label, node} <- column}>
            <rect
              x={Enum.at([194, 490, 786], i)}
              y={node.y}
              width="13"
              height={node.h}
              rx="2"
              fill={if i == 0, do: @colors[label], else: "#aed4eb"}
            />
            <text
              x={Enum.at([182, 496, 812], i)}
              y={node.y + node.h / 2 + 5}
              text-anchor={Enum.at(["end", "middle", "start"], i)}
              class="flow-name"
            >
              {String.slice(label, 0, if(i == 2, do: 28, else: 19))}
              <title>{label} · {node.count} bindings</title>
            </text>
          </g>
        </g>
      </svg>
    </div>
    """
  end
end
