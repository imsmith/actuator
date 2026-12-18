defmodule Actuator.Authoring.Derive do
  @moduledoc """
  Derives everything the session shows from a parsed document and the
  catalog (PRD PR-01, D3): the templates each action fires, the terms the
  trigger needs, the YANG data model, the cpn-spec action model, the
  policy statement, a sample trigger, and the diagnostics.

  Diagnostics are facts in a fixed vocabulary. Nothing here raises.
  """

  alias Actuator.ApiSpecs.ApiSpec
  alias Actuator.Authoring.{Catalog, Document, Template}
  alias Actuator.Authoring.Document.Action

  @typedoc "An action, its template, its slot bindings, and its snapshot template (nil for observe)."
  @type resolved ::
          {Action.t(), Template.t() | nil, %{String.t() => String.t()}, Template.t() | nil}

  @effects ~w(tighten relax observe)

  @reserved ~w(inbox done)

  @doc "Each action with its template (nil when the spec or operation is unknown) and slot bindings."
  @spec resolve_actions(Document.t(), Catalog.t()) :: [resolved]
  def resolve_actions(%Document{} = doc, %Catalog{} = catalog) do
    fields = trigger_fields(doc)

    for action <- doc.actions do
      action = expand(action, catalog)
      template = template(action, catalog)

      bindings =
        case template do
          nil -> action.slots
          %Template{slots: slots} -> auto_bind(slots, action.slots, fields)
        end

      {action, template, bindings, snapshot_template(action, catalog)}
    end
  end

  defp snapshot_template(%Action{snapshot: nil}, _catalog), do: nil

  defp snapshot_template(%Action{source: {:fire, spec, _}, snapshot: op}, catalog),
    do: template(%Action{source: {:fire, spec, op}}, catalog)

  defp snapshot_template(_action, _catalog), do: nil

  @doc "Term name to YANG typedef body for every term the trigger names. Document terms shadow the catalog."
  @spec terms(Document.t(), Catalog.t()) :: %{String.t() => String.t()}
  def terms(%Document{} = doc, %Catalog{} = catalog) do
    for {_field, term} <- doc.trigger || [], body = term_body(term, doc, catalog), into: %{} do
      {term, body}
    end
  end

  @doc "The YANG module: one typedef per term and a `trigger` container with one leaf per field."
  @spec yang(Document.t(), %{String.t() => String.t()}) :: String.t()
  def yang(%Document{} = doc, terms) do
    name = module_name(doc)

    import_line =
      if Enum.any?(terms, fn {_, b} -> b =~ "inet:" end),
        do: "  import ietf-inet-types { prefix inet; }\n",
        else: ""

    typedefs =
      for {term, body} <- Enum.sort(terms), into: "" do
        "  typedef #{term} {\n#{indent(body, 4)}\n  }\n"
      end

    leaves =
      for {field, term} <- doc.trigger || [], into: "" do
        "    leaf #{field} { type #{term}; }\n"
      end

    """
    module #{name} {
      namespace "urn:actuator:#{name}";
      prefix #{name};
    #{import_line}
    #{typedefs}  container trigger {
    #{leaves}  }
    }
    """
  end

  @doc "The cpn-spec 1.0 source: a chain from `inbox` through one transition per action to `done`."
  @spec net(Document.t(), [resolved]) :: String.t()
  # ponytail: chain-shaped net in document order; branching and joins when a policy needs them
  def net(%Document{cpn: text}, _) when is_binary(text), do: text

  def net(%Document{} = doc, resolved) do
    name = module_name(doc)
    actions = resolved |> Enum.map(fn {a, _, _, _} -> a.name end) |> Enum.uniq()
    places = ["inbox" | Enum.map(Enum.drop(actions, -1), &"after-#{&1}")] ++ ["done"]

    place_lines =
      for p <- places, into: "", do: "place #{p} -type #{name}:trigger\n"

    transitions =
      actions
      |> Enum.zip(Enum.chunk_every(places, 2, 1, :discard))
      |> Enum.map_join("", fn {t, [from, to]} ->
        "transition #{t} {\n  in  {#{from} r}\n  out {#{to} $r}\n}\n"
      end)

    "cpn-spec 1.0\nyang import #{name}\n#{place_lines}#{transitions}"
  end

  @doc "The policy statement: the author's prose, then the derived sentence."
  @spec statement(Document.t(), [resolved]) :: String.t()
  def statement(%Document{} = doc, resolved) do
    fields = Enum.map_join(doc.trigger || [], ", ", fn {f, t} -> "#{f} (#{t})" end)

    actions =
      Enum.map_join(resolved, ", then ", fn
        {%Action{source: {:fire, spec, op}, snapshot: snap}, _, bindings, _} ->
          slots =
            Enum.map_join(Enum.sort(bindings), ", ", fn {s, f} ->
              "#{s} = " <> if(String.starts_with?(f, ~s(")), do: f, else: "$#{f}")
            end)

          before = if snap, do: "snapshot with #{snap}, then ", else: ""
          before <> "fire #{op} on #{spec}" <> if(slots == "", do: "", else: " with #{slots}")

        {%Action{name: n}, _, _, _} ->
          "fire #{n}"
      end)

    derived = "When a caller posts a trigger with #{fields}, #{actions}, then done."
    String.trim("#{doc.prose}\n\n#{derived}")
  end

  @doc "One sample trigger token: first enum, an example address, or `example-FIELD`."
  @spec sample(Document.t(), %{String.t() => String.t()}) :: map()
  def sample(%Document{} = doc, terms) do
    for {{field, term}, index} <- Enum.with_index(doc.trigger || []), into: %{} do
      body = Map.get(terms, term, "")

      value =
        cond do
          m = Regex.run(~r/enum\s+"?([\w-]+)"?/, body) ->
            Enum.at(m, 1)

          body =~ "type boolean;" ->
            true

          bounds =
              Regex.run(~r/type\s+u?int(?:8|16|32|64)\s*\{\s*range\s+"?(-?\d+)\.\.(-?\d+)"/, body) ->
            [_, low, high] = bounds
            min(String.to_integer(low) + index, String.to_integer(high))

          Regex.match?(~r/type u?int(8|16|32|64);/, body) ->
            1

          body =~ "inet:ipv4-address" ->
            "192.0.2.1"

          body =~ "inet:ipv6-address" ->
            "2001:db8::1"

          body =~ "ip-prefix" ->
            "10.0.0.1/32"

          true ->
            "example-#{field}"
        end

      {field, value}
    end
  end

  @doc "Facts about the document, in a fixed vocabulary, plus net and data model parse problems."
  @spec diagnostics(Document.t(), Catalog.t(), [resolved]) :: [String.t()]
  def diagnostics(%Document{} = doc, %Catalog{} = catalog, resolved) do
    fields = trigger_fields(doc)
    names = Enum.map(resolved, fn {a, _, _, _} -> a.name end)
    used_fields = resolved |> Enum.flat_map(fn {_, _, b, _} -> Map.values(b) end) |> MapSet.new()

    structural =
      List.flatten([
        if(is_nil(doc.trigger), do: ["no trigger block"], else: []),
        if(doc.actions == [], do: ["no action blocks"], else: []),
        for({t, _} <- Enum.uniq(doc.trigger || []), t == nil, do: []),
        for(
          {_, term} <- Enum.uniq_by(doc.trigger || [], &elem(&1, 1)),
          is_nil(term_body(term, doc, catalog)),
          do: "term #{term} is not in the catalog or the document"
        ),
        for(
          n <- Enum.uniq(names),
          Enum.count(names, &(&1 == n)) > 1,
          do: "action #{n} appears twice"
        ),
        for(n <- Enum.uniq(names), n in @reserved, do: "action #{n} is a reserved place name"),
        Enum.flat_map(resolved, &action_diagnostics(&1, catalog, fields)),
        # A detection-id field names the detection (PRD PR-07); it is used by intake, not by an action.
        for(
          {f, term} <- doc.trigger || [],
          f not in used_fields,
          term != "detection-id",
          do: "trigger field #{f} is not used by any action"
        )
      ])

    structural ++
      net_diagnostics(doc, resolved) ++
      yang_diagnostics(doc, catalog) ++ scenario_diagnostics(doc, catalog)
  end

  @doc """
  The version's scenarios (PRD PR-16): the document's inline `scenario`
  blocks, then every scenario of each catalog feature the `scenarios` block
  names, in document order. Bodies that do not parse are left out and
  reported by `diagnostics/3`.
  """
  @spec scenarios(Document.t(), Catalog.t()) :: [Actuator.Scenarios.Gherkin.Scenario.t()]
  def scenarios(%Document{} = doc, %Catalog{} = catalog) do
    inline =
      for %{name: name, body: body} <- doc.scenarios,
          {:ok, %{scenarios: [s]}} <- [parse_inline(name, body)],
          do: s

    from_catalog =
      for stem <- doc.scenario_refs, %{scenarios: ss} <- [catalog.scenarios[stem]], s <- ss, do: s

    inline ++ from_catalog
  end

  defp parse_inline(name, body) do
    Actuator.Scenarios.Gherkin.parse("Feature: inline\nScenario: #{name}\n#{body}\n")
  end

  defp scenario_diagnostics(doc, catalog) do
    unknown =
      for stem <- doc.scenario_refs,
          is_nil(catalog.scenarios[stem]),
          do: "scenarios: no catalog feature named #{stem}"

    broken =
      for %{name: name, body: body, line: line} <- doc.scenarios,
          {:error, {l, msg}} <- [parse_inline(name, body)],
          do: "scenario #{name} line #{line + l - 2}: #{msg}"

    several =
      for %{name: name, body: body} <- doc.scenarios,
          {:ok, %{scenarios: ss}} <- [parse_inline(name, body)],
          length(ss) != 1,
          do: "scenario #{name}: a scenario block holds one scenario"

    unknown ++ broken ++ several
  end

  defp action_diagnostics({action, template, bindings, snapshot}, catalog, fields) do
    effect_diagnostics(action, template, snapshot) ++
      template_diagnostics({action, template, bindings}, catalog, fields)
  end

  defp effect_diagnostics(
         %Action{name: name, effect: effect, snapshot: snap} = action,
         template,
         snapshot
       ) do
    List.flatten([
      if(effect not in @effects,
        do: ["effect #{effect} is not tighten, relax or observe"],
        else: []
      ),
      if(effect in ["tighten", "relax"] and is_nil(snap),
        do: ["action #{name} changes configuration without a snapshot"],
        else: []
      ),
      case {snap, template, snapshot, action.source} do
        {op, %Template{}, nil, {:fire, spec, _}} when is_binary(op) ->
          ["snapshot operation #{op} is not in #{spec}"]

        {op, _, %Template{method: m}, _} when is_binary(op) and m != "get" ->
          ["snapshot operation #{op} is not a read"]

        _ ->
          []
      end
    ])
  end

  defp template_diagnostics({%Action{source: {:use, name}}, nil, _}, catalog, _fields) do
    case Map.fetch(catalog.actions, name) do
      :error ->
        ["catalog action #{name} is not in the catalog"]

      {:ok, text} ->
        case Document.action_from_text(name, text, 1) do
          {:ok, _, _} ->
            []

          {:error, _} ->
            [
              "catalog action #{name} needs a first line fire SPEC OPERATION or use CATALOG_ACTION"
            ]
        end
    end
  end

  defp template_diagnostics({%Action{source: {:fire, spec, op}}, nil, _}, catalog, _fields) do
    if Map.has_key?(catalog.specs, spec),
      do: ["operation #{op} is not in #{spec}"],
      else: ["spec #{spec} is not in the catalog"]
  end

  defp template_diagnostics(
         {%Action{name: name} = action, %Template{} = t, bindings},
         _catalog,
         fields
       ) do
    slot_names = Enum.map(t.slots, & &1.name)

    unbound =
      for s <- slot_names,
          not bound?(Map.get(bindings, s), fields),
          do: "slot #{s} of #{name} has no binding"

    unknown =
      for s <- Map.keys(action.slots) -- slot_names, do: "slot #{s} is not in #{t.operation}"

    unbound ++ unknown
  end

  defp bound?(nil, _fields), do: false
  defp bound?(field, fields), do: field in fields or String.match?(field, ~r/^".*"$/s)

  defp net_diagnostics(doc, resolved) do
    case ExCpn.parse(net(doc, resolved)) do
      {:ok, net} ->
        case ExCpn.validate(net) do
          {:ok, _} -> []
          {:error, problems} -> Enum.map(problems, &"net: #{problem_text(&1)}")
        end

      {:error, {line, msg}} ->
        ["net: line #{line}: #{msg}"]
    end
  end

  defp yang_diagnostics(doc, catalog) do
    case ExYang.parse(yang(doc, terms(doc, catalog))) do
      {:ok, _} ->
        []

      {:error, reasons} when is_list(reasons) ->
        Enum.map(reasons, &"data model: #{problem_text(&1)}")

      {:error, reason} ->
        ["data model: #{problem_text(reason)}"]
    end
  end

  defp problem_text(%{message: m}) when is_binary(m), do: m
  defp problem_text({:error, m}), do: problem_text(m)
  defp problem_text({_, m}) when is_binary(m), do: m
  defp problem_text(m) when is_binary(m), do: m
  defp problem_text(other), do: inspect(other)

  defp expand(%Action{source: {:use, name}} = action, catalog) do
    case Map.fetch(catalog.actions, name) do
      {:ok, text} ->
        case Document.action_from_text(action.name, text, action.line) do
          {:ok, expanded, _} ->
            %{
              expanded
              | slots: Map.merge(expanded.slots, action.slots),
                snapshot: action.snapshot || expanded.snapshot,
                effect: if(action.effect == "observe", do: expanded.effect, else: action.effect)
            }

          {:error, _} ->
            action
        end

      :error ->
        action
    end
  end

  defp expand(action, _catalog), do: action

  defp template(%Action{source: {:fire, spec, op_id}}, catalog) do
    with {:ok, document} <- Map.fetch(catalog.specs, spec),
         %{} = op <- Enum.find(ApiSpec.operations(document), &(&1.id == op_id)) do
      Template.from_operation(spec, document, op)
    else
      _ -> nil
    end
  end

  defp template(_action, _catalog), do: nil

  defp auto_bind(slots, explicit, fields) do
    for %Template.Slot{name: s} <- slots, into: %{} do
      cond do
        Map.has_key?(explicit, s) -> {s, explicit[s]}
        s in fields -> {s, s}
        true -> {s, nil}
      end
    end
    |> Enum.reject(fn {_, v} -> is_nil(v) end)
    |> Map.new()
  end

  defp term_body(term, doc, catalog) do
    cond do
      Map.has_key?(doc.terms, term) ->
        doc.terms[term]

      typedef = catalog.terms[term] ->
        {:ok, text} = ExYang.encode(typedef)

        text
        |> String.trim()
        |> String.replace(~r/^typedef\s+\S+\s*\{\n?/, "")
        |> String.replace(~r/\n?\}\s*$/, "")
        |> dedent()

      true ->
        nil
    end
  end

  defp trigger_fields(doc), do: Enum.map(doc.trigger || [], &elem(&1, 0))

  def module_name(%Document{name: nil}), do: "policy"

  def module_name(%Document{name: name}) do
    name |> String.downcase() |> String.replace(~r/[^a-z0-9]+/, "-") |> String.trim("-")
  end

  defp indent(text, n),
    do: text |> String.split("\n") |> Enum.map_join("\n", &(String.duplicate(" ", n) <> &1))

  defp dedent(text) do
    lines = String.split(text, "\n")

    min =
      lines
      |> Enum.reject(&(String.trim(&1) == ""))
      |> Enum.map(&(String.length(&1) - String.length(String.trim_leading(&1))))
      |> Enum.min(fn -> 0 end)

    Enum.map_join(lines, "\n", &String.slice(&1, min..-1//1))
  end
end
