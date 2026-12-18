defmodule Actuator.Authoring.Loop do
  @moduledoc """
  The buffer loop behind `/author`: one record in, every buffer out. Each
  buffer is a projection of the record; an edit to a buffer is routed back
  to the record by that buffer's reverse mapping, then everything is
  re-derived. The projection the authoring session accepts is built from the
  same state, so dry run, scenarios, accept and artifacts are the session's.

  Buffers: `transcript` (said, heard, policies), `rule`, `policy`,
  `model:<module>`, `cpn` (net plus `# bindings.tcl` rows), `inbound`,
  `inbound-spec`, `outbound`.
  """

  alias Actuator.Authoring.{
    Catalog,
    Derive,
    Derive2,
    Lens,
    Mustache,
    Namespaces,
    Policy,
    Record,
    Reverse,
    Rule,
    Session
  }

  alias Actuator.Authoring.Document
  alias Actuator.Authoring.Session.Projection
  alias Actuator.Authoring.Vocabulary.{Grammar, Reading, Things}

  defstruct record: nil,
            catalog: nil,
            ctx: nil,
            reading: [],
            lines: [],
            owners: [],
            policies: [],
            doc: nil,
            fields: [],
            rows: [],
            imports: [],
            buffers: %{},
            segments: [],
            marks: [],
            lints: %{},
            bus: [],
            projection: nil,
            rule: "",
            results: [],
            last_thing: nil

  @type t :: %__MODULE__{}
  @type lint :: %{line: non_neg_integer, msg: String.t(), sev: :err | :warn}

  @bindings_marker "# bindings.tcl"

  @doc "Derives every buffer from a record."
  @spec new(Record.t(), Catalog.t()) :: t
  def new(%Record{} = record, %Catalog{} = catalog) do
    derive(%__MODULE__{record: record, catalog: catalog})
  end

  @doc "The author said something: heard, or a hint on the bus."
  @spec say(t, String.t()) :: t
  def say(%__MODULE__{record: r} = loop, utterance) do
    utterance = String.trim(utterance)

    if utterance == "" do
      loop
    else
      loop = derive(%{loop | record: %{r | said: r.said ++ [utterance], heard: r.heard ++ [nil]}})
      hints = for {k, msg} <- List.last(loop_results(loop)) || [], k in [:hint, :warn], do: msg

      loop =
        if loop.ctx.things == [],
          do:
            bus(
              loop,
              "transcript",
              "no target: say `target NAME` (#{Enum.map_join(Map.keys(loop.catalog.specs), ", ", & &1)})"
            ),
          else: loop

      Enum.reduce(hints, loop, &bus(&2, "transcript", &1))
    end
  end

  @doc "A buffer was edited: route the change back to the record and re-derive."
  @spec edited(t, String.t(), String.t()) :: t
  def edited(%__MODULE__{} = loop, buffer, text) do
    if loop.buffers[buffer] == text do
      loop
    else
      route(loop, buffer, text)
    end
  rescue
    e ->
      refuse(loop, buffer, text, [
        %{line: 0, msg: Exception.message(e) |> String.slice(0, 200), sev: :err}
      ])
  end

  # The edit is not applied: the buffer keeps the author's text, the lint says why, the projection says so too.
  defp refuse(loop, buffer, text, lints) do
    loop = %{
      loop
      | buffers: Map.put(loop.buffers, buffer, text),
        lints: Map.put(loop.lints, buffer, lints)
    }

    %{loop | projection: projection(loop)}
  end

  @doc "Change a CommonRule modality at the vocabulary line that owns it."
  def modality(loop, ref, mode) when mode in ~w(obligatory permitted forbidden necessary) do
    case Enum.find(loop.policies, &(&1["ref"] == ref)) do
      nil ->
        loop

      policy ->
        lines =
          List.update_at(loop.lines, policy["line"] - 1, fn line ->
            code = Rule.code(line)
            rest = String.replace_prefix(line, code, "")

            updated =
              cond do
                code =~ ~r/modality=[\w-]+/ ->
                  Regex.replace(~r/modality=[\w-]+/, code, "modality=" <> mode)

                String.ends_with?(String.trim(code), "]") ->
                  Regex.replace(~r/\]\s*$/, code, ",modality=" <> mode <> "]")

                true ->
                  String.trim_trailing(code) <> " [modality=" <> mode <> "]"
              end

            updated <> rest
          end)

        %{loop | lines: lines} |> pin() |> derive() |> bus("policy", "#{ref} → #{mode}")
    end
  end

  def modality(loop, _, _), do: loop

  @doc "A prompt line under a pane."
  @spec prompt(t, String.t(), String.t()) :: t
  def prompt(%__MODULE__{} = loop, pane, line), do: Actuator.Authoring.Repl.eval(loop, pane, line)

  @doc "What accept stores beside the version: the record, `policies.cr` and the rule."
  @spec extra(t) :: %{author_record: String.t(), policies: String.t(), rule: String.t()}
  def extra(%__MODULE__{} = loop) do
    %{
      author_record: Record.encode(loop.record),
      policies: Policy.records(loop.policies),
      rule: loop.rule
    }
  end

  @doc "Re-derives the record. Set `record` first."
  @spec derive(t) :: t
  def derive(%__MODULE__{record: r, catalog: catalog} = loop) do
    pkg = r.name || "untitled"
    target = r.target
    mod = Map.get(r.namespaces, target || "", String.upcase(target || "MOD"))

    things =
      if target && catalog.specs[target],
        do: Things.from_spec(target, catalog.specs[target]),
        else: []

    transforms = Record.transforms(r)
    lints = %{}

    {grammar, lints} =
      case Grammar.parse(transforms.grammar) do
        {:ok, g} -> {g, lints}
        {:error, {l, m}} -> {nil, Map.put(lints, "grammar", [%{line: l, msg: m, sev: :err}])}
      end

    {reading, lints} =
      case Reading.parse(transforms.reading) do
        {:ok, rules} -> {rules, lints}
        {:error, {l, m}} -> {[], Map.put(lints, "reading", [%{line: l, msg: m, sev: :err}])}
      end

    ctx = %{grammar: grammar, things: things, civ: catalog.civ, pkg: pkg, mod: mod}
    imports = imports(r, catalog)
    {_ns_table, ns_lints} = Namespaces.table(imports, %{name: target || pkg}, r.namespaces)
    ns_lints = Enum.map(ns_lints, &Map.put(&1, :line, 0))

    target_lint =
      if target && catalog.specs[target] == nil,
        do: [
          %{
            line: 0,
            msg:
              "target #{target} is not in the catalog: #{Enum.map_join(Map.keys(catalog.specs), ", ", & &1)}",
            sev: :err
          }
        ],
        else: []

    loop = %{
      loop
      | ctx: ctx,
        reading: reading,
        imports: imports,
        lints:
          lints
          |> Map.put("model:#{pkg}", ns_lints)
          |> Map.put(
            "transcript",
            target_lint ++
              if(catalog.civ == nil,
                do: [
                  %{
                    line: 0,
                    msg: "no vocabulary in the catalog: catalog/vocabulary/catalog-v1.csv",
                    sev: :warn
                  }
                ],
                else: []
              )
          )
    }

    loop = hear(loop)

    {policies, plints} =
      if grammar && things != [],
        do: Policy.from_lines(loop.lines, ctx),
        else:
          {[],
           if(things == [],
             do: [
               %{
                 line: 0,
                 msg:
                   "no target: say `target NAME` (#{Enum.map_join(Map.keys(catalog.specs), ", ", & &1)})",
                 sev: :warn
               }
             ],
             else: []
           )}

    loop = %{
      loop
      | policies: policies,
        lints: Map.update(loop.lints, "transcript", plints, &(&1 ++ plints))
    }

    {rule, segments} =
      cond do
        r.rule -> {r.rule, []}
        true -> Rule.render(policies, transforms.code, ctx)
      end

    rule_lints = Rule.lint(rule)
    doc = Rule.parse(rule)
    fields = Derive2.fields(policies, things, r.fields)
    {cpn, rows} = Derive2.net(pkg, doc, things, ctx, r.transitions)
    bindings = Actuator.Artifacts.encode_bindings_rows(rows)
    inbound_path = r.inbound || "/t/#{pkg}"
    revert? = Enum.any?(doc.handlers, &String.ends_with?(&1.event, "_REVERT"))
    inbound = Derive2.inbound_spec(pkg, inbound_path, fields, revert?)
    outbound = Derive2.outbound(doc, things, ctx)

    buffers =
      %{
        "rule" => rule,
        "policy" => Policy.text(policies, transforms.policy),
        "model:#{pkg}" => Derive2.yang(pkg, policies, things, imports, r.fields),
        "cpn" =>
          cpn <>
            "\n#{@bindings_marker} — transition spec operation effect snapshot timeout_ms {slot field …}\n" <>
            bindings,
        "inbound-spec" => Derive2.inbound_text(inbound),
        "inbound" => inbound_text(inbound_path, fields, doc),
        "outbound" => outbound_text(outbound)
      }
      |> Map.merge(Map.new(imports, fn m -> {"model:#{m.name}", m.source} end))

    unenforced =
      for {line, n} <- Enum.with_index(String.split(cpn, "\n"), 1),
          String.starts_with?(String.trim(line), "# if "),
          do: %{
            line: n,
            msg:
              "not enforced by the net: #{String.trim(line) |> String.replace_prefix("# ", "")} — the runtime does not carry the observed value",
            sev: :warn
          }

    loop = %{
      loop
      | policies: policies,
        rule: rule,
        doc: doc,
        fields: fields,
        rows: rows,
        segments: segments,
        marks: Lens.marks(segments, rule),
        buffers: buffers,
        lints:
          Map.merge(loop.lints, %{"rule" => rule_lints, "cpn" => unenforced, "inbound-spec" => []})
    }

    loop = %{loop | buffers: Map.put(loop.buffers, "transcript", transcript(loop))}
    loop = %{loop | projection: projection(loop)}

    # Lints with no line have no line to underline: they go to the bus, once.
    loop.lints
    |> Enum.flat_map(fn {buf, ls} -> for %{line: 0, msg: m} <- ls, do: {buf, m} end)
    |> Enum.reduce(loop, fn {buf, m}, loop ->
      if Enum.any?(loop.bus, &(&1.text == m)), do: loop, else: bus(loop, buf, m)
    end)
  end

  # ── hearing: said → lines, pinned heard lines first ──

  defp hear(%{record: r, reading: reading, ctx: ctx, catalog: catalog} = loop) do
    base = %{reading: reading, civ: catalog.civ, things: ctx.things, last_thing: nil}

    cond do
      r.said == [] and r.rule ->
        {:ok, lines} = Reverse.rule_to_vocab(r.rule, [], ctx)
        %{loop | lines: lines, owners: Enum.map(lines, fn _ -> nil end), results: []}

      true ->
        {results, _} =
          r.said
          |> Enum.zip(pad(r.heard, length(r.said)))
          |> Enum.map_reduce(base, fn {said, heard}, rctx ->
            case heard do
              nil -> Reading.tighten(said, rctx)
              pinned -> {Enum.map(String.split(pinned, "\n"), &{:ok, &1}), rctx}
            end
          end)

        owned =
          for {res, i} <- Enum.with_index(results), {:ok, line} <- res, do: {line, i}

        %{
          loop
          | lines: Enum.map(owned, &elem(&1, 0)),
            owners: Enum.map(owned, &elem(&1, 1)),
            results: results
        }
    end
  end

  defp loop_results(loop), do: loop.results

  defp pad(list, n) when length(list) >= n, do: list
  defp pad(list, n), do: list ++ List.duplicate(nil, n - length(list))

  # Pins the current lines back onto the record's heard entries, by owner.
  defp pin(%{record: r, lines: lines, owners: owners} = loop) do
    heard =
      lines
      |> Enum.zip(owners)
      |> Enum.group_by(&elem(&1, 1), &elem(&1, 0))
      |> Enum.reduce(pad(r.heard, length(r.said)), fn
        {nil, _}, acc -> acc
        {i, ls}, acc -> List.replace_at(acc, i, Enum.join(ls, "\n"))
      end)

    %{loop | record: %{r | heard: heard}}
  end

  defp imports(%Record{imports: names}, %Catalog{modules: modules}) do
    for name <- names, (source = Map.get(modules, name)) != nil do
      prefix =
        case ExYang.parse(source) do
          {:ok, mod} -> Map.get(mod, :prefix) || prefix_of(source)
          _ -> prefix_of(source)
        end

      %{name: name, prefix: prefix, source: source}
    end
  end

  defp prefix_of(source) do
    case Regex.run(~r/^\s*prefix\s+([\w.-]+)\s*;/m, source) do
      [_, p] -> p
      nil -> nil
    end
  end

  # ── the transcript buffer ──

  defp transcript(
         %{record: r, lines: lines, owners: owners, policies: policies, lints: lints} = loop
       ) do
    hints =
      for {res, i} <- Enum.with_index(loop_results(loop)),
          {k, msg} <- res,
          k in [:hint, :warn],
          do: {i, msg}

    plints = Map.get(lints, "transcript", [])

    r.said
    |> Enum.with_index()
    |> Enum.map_join("\n", fn {said, i} ->
      heard =
        for {line, ^i} <- Enum.zip(lines, owners) do
          n = Enum.find_index(lines, &(&1 == line)) + 1
          notes = for %{line: ^n, msg: m, sev: sev} <- plints, do: "       #{sev}  #{m}"
          pol = Enum.find(policies, &(&1["line"] == n))

          pol_lines =
            if pol,
              do:
                pol
                |> policy_text(loop)
                |> String.split("\n")
                |> Enum.reject(&(String.trim(&1) == ""))
                |> Enum.map(&("       " <> &1)),
              else: []

          Enum.join(["heard  #{line}" | notes ++ pol_lines], "\n")
        end

      Enum.join(
        ["you    #{said}" | heard ++ for({^i, msg} <- hints, do: "       hint  #{msg}")],
        "\n"
      )
    end)
  end

  defp policy_text(policy, %{record: r}), do: Mustache.render(Record.transforms(r).policy, policy)

  defp inbound_text(path, fields, doc) do
    ev =
      doc.handlers
      |> Enum.find(&(not String.ends_with?(&1.event, "_REVERT")))
      |> then(&((&1 && &1.event) || "CMD_?"))

    "POST #{path}   ; #{ev}\n" <>
      Enum.map_join(
        fields,
        "\n",
        &"  #{&1.name}: #{&1.type}#{if &1.mandatory, do: "   ; mandatory", else: ""}"
      ) <> "\n"
  end

  defp outbound_text([]),
    do: "; no commands yet — each [MODULE::verb] becomes one client request\n"

  defp outbound_text(reqs) do
    Enum.map_join(reqs, "\n\n", fn r ->
      "▶ #{r.request}\n  ; step #{r.step} · #{r.mod}::#{r.verb} · #{r.effect} · #{r.event}"
    end) <> "\n"
  end

  # ── routing edits ──

  defp route(%{record: r} = loop, "rule", text) do
    case Rule.lint(text) do
      [_ | _] = lints ->
        refuse(loop, "rule", text, lints)

      [] when loop.segments == [] ->
        derive(%{loop | record: %{r | rule: text}}) |> bus("rule", "rule → authored")

      [] ->
        case Lens.edit(loop.buffers["rule"], text, loop.segments) do
          :derived ->
            loop

          {:info, path, value} ->
            case Lens.apply_info(loop.lines, loop.policies, loop.ctx.grammar, path, value) do
              {:ok, lines} ->
                %{loop | lines: lines} |> pin() |> derive() |> bus("rule", "#{path} → #{value}")

              :error ->
                rule_speaks(loop, text)
            end

          {:frame, range, repl} ->
            code = Lens.apply_frame(Record.transforms(r).code, range, repl)
            derive(%{loop | record: %{r | code: code}}) |> bus("rule", "frame → code template")

          :both ->
            rule_speaks(loop, text)
        end
    end
  end

  defp route(loop, "transcript", text) do
    old = loop.lines
    new = for "heard  " <> l <- String.split(text, "\n"), do: l
    tokens = fn l -> Regex.scan(~r/"[^"]*"|\[[^\]]*\]|\S+/, Rule.code(l)) |> List.flatten() end
    keywords = if loop.ctx.grammar, do: Grammar.keywords(loop.ctx.grammar), else: []

    renames =
      if length(old) == length(new) do
        Enum.zip(old, new)
        |> Enum.flat_map(fn {o, n} ->
          to = tokens.(o)
          tn = tokens.(n)

          if length(to) == length(tn),
            do:
              for(
                {a, b} <- Enum.zip(to, tn),
                a != b,
                String.upcase(a) in keywords,
                Regex.match?(~r/^[A-Za-z_]+$/, b),
                do: {String.upcase(a), String.upcase(b)}
              ),
            else: [:not_a_rename]
        end)
      else
        [:not_a_rename]
      end

    cond do
      renames != [] and :not_a_rename not in renames ->
        r = loop.record
        t = Record.transforms(r)

        {grammar, reading} =
          Enum.reduce(Enum.uniq(renames), {t.grammar, t.reading}, fn {from, to}, {g, rd} ->
            {Grammar.rename_terminal(g, from, to), Regex.replace(~r/\b#{from}\b/, rd, to)}
          end)

        lines =
          Enum.map(old, fn l ->
            Enum.reduce(Enum.uniq(renames), l, fn {from, to}, l -> rename_code(l, from, to) end)
          end)

        %{loop | lines: lines, record: %{r | grammar: grammar, reading: reading}}
        |> pin()
        |> derive()
        |> bus(
          "transcript",
          Enum.map_join(Enum.uniq(renames), ", ", fn {a, b} -> "#{a} → #{b}" end) <>
            " in the grammar"
        )

      new == old ->
        bus(loop, "transcript", "only heard lines are edited here; say new things in the omnibox")

      length(old) == length(new) ->
        %{loop | lines: new} |> pin() |> derive() |> bus("transcript", "heard line pinned")

      true ->
        bus(
          loop,
          "transcript",
          "heard lines are edited in place, not added or removed; say new things in the omnibox"
        )
    end
  end

  defp route(loop, "cpn", text) do
    [cpn | rest] = String.split(text, @bindings_marker, parts: 2)
    bindings = rest |> List.first("") |> String.split("\n") |> Enum.drop(1) |> Enum.join("\n")

    case Reverse.cpn_to_rule(cpn, bindings, loop.ctx) do
      {:ok, rule} ->
        loop = %{loop | lints: Map.put(loop.lints, "cpn", [])}
        rule_speaks(loop, rule) |> bus("cpn", "action model → rule")

      {:error, lints} ->
        refuse(loop, "cpn", text, lints)
    end
  end

  defp route(%{record: r} = loop, "inbound-spec", text) do
    case Reverse.apply_inbound_spec(text, %{pkg: r.name, fields: loop.fields}) do
      {:ok, %{pkg: pkg, path: path, new_fields: new}} ->
        derive(%{loop | record: %{r | name: pkg, inbound: path, fields: r.fields ++ new}})
        |> bus(
          "inbound-spec",
          "#{path}#{if new != [], do: " · " <> Enum.map_join(new, ", ", &elem(&1, 0)), else: ""}"
        )

      {:error, lint} ->
        refuse(loop, "inbound-spec", text, [lint])
    end
  end

  defp route(%{record: r} = loop, "model:" <> name, text) when name != "" do
    cond do
      name == r.name ->
        case ExYang.parse(text) do
          {:ok, _} ->
            declared =
              for [_, leaf, type] <-
                    Regex.scan(~r/^\s*leaf\s+([\w-]+)\s*\{\s*type\s+([\w:.-]+)/m, text),
                  leaf not in Enum.map(Derive2.fields(loop.policies, loop.ctx.things), & &1.name),
                  do: {leaf, type}

            derive(%{loop | record: %{r | fields: declared}})
            |> bus(
              "model:#{name}",
              "trigger leaves: #{Enum.map_join(declared, ", ", &elem(&1, 0))}"
            )

          {:error, reason} ->
            refuse(loop, "model:#{name}", text, [
              %{line: 0, msg: inspect(reason) |> String.slice(0, 200), sev: :err}
            ])
        end

      Map.has_key?(loop.catalog.modules, name) ->
        # An imported module edited in place: the catalog copy follows the
        # buffer and everything re-derives. The front end persists the copy.
        case ExYang.parse(text) do
          {:ok, %ExYang.Model.Module{name: declared}} when declared == name ->
            catalog = %{loop.catalog | modules: Map.put(loop.catalog.modules, name, text)}
            derive(%{loop | catalog: catalog}) |> bus("model:#{name}", "#{name} edited")

          {:ok, %ExYang.Model.Module{name: declared}} ->
            refuse(loop, "model:#{name}", text, [
              %{
                line: 0,
                msg: "this buffer is #{name}; the text declares module #{declared}",
                sev: :err
              }
            ])

          {:ok, _} ->
            refuse(loop, "model:#{name}", text, [
              %{line: 0, msg: "must be a module, not a submodule", sev: :err}
            ])

          {:error, reason} ->
            refuse(loop, "model:#{name}", text, [
              %{line: 0, msg: inspect(reason) |> String.slice(0, 200), sev: :err}
            ])
        end

      true ->
        bus(loop, "model:#{name}", "#{name} is not a known module")
    end
  end

  defp route(loop, buffer, _text),
    do:
      bus(
        loop,
        buffer,
        "#{buffer} is derived; edit the rule, the heard lines, the action model or the inbound spec"
      )

  # The rule text is the authority: the vocabulary follows, then the rule is re-derived from it.
  defp rule_speaks(loop, text) do
    case Reverse.rule_to_vocab(text, loop.lines, loop.ctx) do
      {:ok, lines} when lines != [] ->
        owners = Enum.map(Enum.with_index(lines), fn {_, i} -> Enum.at(loop.owners, i) end)

        %{loop | lines: lines, owners: owners}
        |> pin()
        |> derive()
        |> bus("rule", "rule → vocabulary")

      _ ->
        refuse(loop, "rule", text, [
          %{line: 0, msg: "no handler the vocabulary can read", sev: :warn}
        ])
    end
  end

  defp rename_code(line, from, to) do
    code = Rule.code(line)
    rest = binary_part(line, byte_size(code), byte_size(line) - byte_size(code))
    Regex.replace(~r/\b#{from}\b/, code, to) <> rest
  end

  @doc "Appends a bus line: who spoke and what changed."
  @spec bus(t, String.t(), String.t()) :: t
  def bus(%__MODULE__{} = loop, origin, text),
    do: %{loop | bus: [%{origin: origin, text: text} | loop.bus]}

  # ── the session's projection ──

  @doc "The projection the authoring session accepts, from this loop's state."
  @spec projection(t) :: Projection.t()
  def projection(
        %__MODULE__{record: r, catalog: catalog, rows: rows, fields: fields, policies: policies} =
          loop
      ) do
    pkg = r.name || "untitled"
    terms = Map.new(fields, &{&1.type, "type #{&1.type};"})

    actions =
      for row <- rows do
        %Document.Action{
          name: row.transition,
          source: {:fire, row.spec, row.operation_id},
          slots: row.slots,
          snapshot: row.snapshot_operation_id,
          effect: row.effect,
          line: 0
        }
      end

    doc = %Document{
      name: pkg,
      prose: Enum.join(r.said, "\n"),
      trigger: Enum.map(fields, &{&1.name, &1.type}),
      terms: terms,
      actions: actions,
      scenarios: scenarios(loop),
      scenario_refs: [],
      problems: []
    }

    resolved = Derive.resolve_actions(doc, catalog)
    sample = sample(fields, policies)
    net_source = loop.buffers["cpn"] |> String.split(@bindings_marker, parts: 2) |> hd()

    {net, simulation} =
      case ExCpn.parse(net_source) do
        {:ok, net} -> {net, Actuator.Authoring.Simulate.run(net, resolved, sample)}
        {:error, _} -> {nil, nil}
      end

    diagnostics =
      for {buf, lints} <- loop.lints,
          %{sev: :err, line: l, msg: m} <- lints,
          do: "#{buf} line #{l}: #{m}"

    %Projection{
      document: doc,
      statement: Enum.map_join(policies, "\n", &"#{&1["sym"]} #{&1["statement"]} ≝ #{&1["ref"]}"),
      terms: terms,
      yang_source: loop.buffers["model:#{pkg}"],
      net: net,
      net_source: net_source,
      templates: resolved,
      sample: sample,
      simulation: simulation,
      diagnostics: diagnostics
    }
    |> Session.finish(catalog)
  end

  # One sample token: the first policy's trigger value for its field, the first enum, else an example.
  defp sample(fields, policies) do
    Map.new(fields, fn f ->
      value =
        Enum.find_value(policies, fn p ->
          if p["trig"]["field"] == f.name, do: p["trig"]["value"]
        end) ||
          (f.enums && hd(f.enums)) ||
          if(f.type == "boolean", do: "true", else: "example-#{f.name}")

      {f.name,
       if(f.type == "boolean" and value in ["true", "false"], do: value == "true", else: value)}
    end)
  end

  # One scenario per policy, from the session's fixed step vocabulary.
  defp scenarios(%{policies: policies, doc: doc, rows: rows}) do
    trigs =
      doc.handlers |> Enum.reject(&String.ends_with?(&1.event, "_REVERT")) |> Enum.with_index(1)

    for {p, k} <- Enum.with_index(policies) do
      {_h, i} = Enum.at(trigs, k, {nil, k + 1})
      sfx = if i > 1, do: "-#{i}", else: ""

      steps =
        for row <- rows,
            String.ends_with?(row.transition, sfx),
            i > 1 or not Regex.match?(~r/-\d+$/, row.transition),
            do: row.transition

      thens =
        if p["forbidden"] or steps == [],
          do: ["Then the run is contained"],
          else: Enum.map(steps, &"Then #{&1} fires") ++ ["And the run is contained"]

      %{
        name: p["ref"],
        body:
          Enum.join(
            [
              "Given the detection has #{p["trig"]["field"]} #{p["trig"]["value"]}",
              "When the version runs" | thens
            ],
            "\n"
          ),
        line: p["line"]
      }
    end
  end
end
