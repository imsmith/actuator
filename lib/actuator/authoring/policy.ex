defmodule Actuator.Authoring.Policy do
  @moduledoc """
  The syllogism: vocabulary lines become commonrule policies. Each parsed
  line is resolved against the target's things (the trigger's field and
  value, each action's operation and value) and becomes one policy map, the
  data the policy and code templates render. `records/1` is `policies.cr`,
  one `ExCommonrule` line per policy.
  """

  alias Actuator.Authoring.Mustache
  alias Actuator.Authoring.Vocabulary.{Civ, Grammar, Things}

  @type ctx :: %{
          grammar: Grammar.t(),
          things: [Things.thing()],
          civ: Civ.t(),
          pkg: String.t(),
          mod: String.t()
        }
  @type policy :: %{String.t() => term}
  @type lint :: %{line: pos_integer, msg: String.t(), sev: :err | :warn}

  @modality %{
    "necessary" => {"◻", :necessary},
    "possible" => {"⋄", :possible},
    "impossible" => {"¬⋄", :impossible},
    "obligatory" => {"O", :obligatory},
    "permitted" => {"P", :permitted},
    "forbidden" => {"¬P", :forbidden},
    "known" => {"K", :known}
  }

  @doc "Policies and lints for the lines, in order. A line with an error yields no policy."
  @spec from_lines([String.t()], ctx) :: {[policy], [lint]}
  def from_lines(lines, ctx) do
    {policies, lints, _} =
      lines
      |> Enum.with_index(1)
      |> Enum.reduce({[], [], 0}, fn {line, n}, {ps, ls, i} ->
        case statement(line, n, ctx) do
          {:ok, st, warns} ->
            {[build(st, i + 1, n, ctx) | ps], warns ++ ls, i + 1}

          {:error, errs} ->
            {ps, errs ++ ls, i}
        end
      end)

    {Enum.reverse(policies), lints |> Enum.reverse() |> Enum.sort_by(& &1.line)}
  end

  @doc "The policy buffer: every policy through the template, blank line between."
  @spec text([policy], String.t()) :: String.t()
  def text(policies, template), do: Enum.map_join(policies, "\n", &Mustache.render(template, &1))

  @doc "`policies.cr`: one commonrule record per policy."
  @spec records([policy]) :: String.t()
  def records(policies) do
    policies
    |> Enum.map(fn p ->
      %ExCommonrule.Policy{
        modality: p["cr_modality"],
        statement: p["statement"],
        reference: p["ref"],
        result: p["uuid"],
        narrative: p["narrative"],
        scope: p["scope"],
        justified_by: p["justified"]
      }
    end)
    |> ExCommonrule.encode_all()
  end

  # ── one line → a resolved statement, or errors ──

  defp statement(line, n, ctx) do
    err = &%{line: n, msg: &1, sev: :err}
    warn = &%{line: n, msg: &1, sev: :warn}
    code = Grammar.code_part(line) |> String.trim()
    narrative = narrative(line, code)

    with {:ok, tree} <- Grammar.parse_line(ctx.grammar, line) |> col_error(n),
         {:ok, trig, twarns} <- trigger(tree, ctx, err, warn),
         {:ok, acts, awarns} <- actions(tree, ctx, err, warn) do
      {:ok,
       %{trig: trig, acts: acts, facets: Grammar.facets(tree), narrative: narrative, code: code},
       twarns ++ awarns}
    end
  end

  defp col_error({:ok, tree}, _n), do: {:ok, tree}

  defp col_error({:error, {col, msg}}, n),
    do: {:error, [%{line: n, msg: "column #{col}: #{msg}", sev: :err}]}

  defp narrative(line, code) do
    case String.split(line, ";", parts: 2) do
      [_, c] when byte_size(line) > byte_size(code) -> String.trim(c)
      _ -> code
    end
  end

  defp trigger(tree, ctx, err, warn) do
    case Grammar.find(tree, "trigger") do
      nil ->
        {:error, [err.("no trigger in this statement")]}

      tn ->
        name = Grammar.value(Grammar.find(tn, "thing"))
        held = Grammar.find(tn, "held")
        kv_text = Grammar.value(Grammar.find(held || Grammar.find(tn, "change") || tn, "kv"))
        time = Grammar.value(Grammar.find(tn, "time"))
        thing = Things.find(ctx.things, name || "")
        kv = thing && Things.kv(thing, kv_text || "")

        cond do
          thing == nil ->
            {:error,
             [
               err.(
                 "THING \"#{name}\": nothing in #{ctx.pkg}'s target is called that — #{Enum.map_join(ctx.things, ", ", & &1.name)}"
               )
             ]}

          kv == nil ->
            case Regex.run(~r/^([\w-]+)=/, kv_text || "") do
              [_, f] when not is_map_key(thing.fields, f) ->
                {:error,
                 [
                   err.(
                     "#{thing.name} reports #{Enum.map_join(thing.fields, ", ", &elem(&1, 0))} — not #{f}"
                   )
                 ]}

              _ ->
                {:error, [err.("\"#{kv_text}\": write it as \"field=value\"")]}
            end

          kv.type == "boolean" and kv.value not in ["true", "false"] ->
            {:error, [err.("#{kv.field} is true or false")]}

          kv.type == "enumeration" and kv.value not in enum(thing, kv.field) ->
            {:error, [err.("#{kv.field} ∈ {#{Enum.join(enum(thing, kv.field), ", ")}}")]}

          time != nil and Things.duration(time) == :error ->
            {:error, [err.("TIME \"#{time}\": use a number and unit, e.g. \"10 minutes\"")]}

          true ->
            warns =
              List.wrap(
                held && time == nil &&
                  warn.("DIFFERENCE without TIME — how long must #{kv_text} hold?")
              ) ++
                List.wrap(
                  held == nil && time &&
                    warn.("TIME only applies to DIFFERENCE; CHANGE fires at the edge")
                )

            {:ok, %{thing: thing, kv: kv, held: held != nil, time: time},
             Enum.filter(warns, & &1)}
        end
    end
  end

  defp actions(tree, ctx, err, warn) do
    facets = Grammar.facets(tree)

    case Grammar.all(tree, "action") do
      [] ->
        {:error, [err.("no THING to act on after the trigger")]}

      nodes ->
        nodes
        |> Enum.reduce_while({:ok, [], []}, fn a, {:ok, acc, warns} ->
          name = Grammar.value(Grammar.find(a, "thing"))
          civ_id = Grammar.value(Grammar.find(a, "civ")) || "OBJECT.EDIT"
          civ = Civ.get(ctx.civ, civ_id)
          thing = Things.find(ctx.things, name || "")
          to = Grammar.value(Grammar.find(a, "to"))
          from = Grammar.value(Grammar.find(a, "from"))

          cond do
            civ == nil ->
              {:halt, {:error, [err.("#{civ_id}: not in the behavior catalog")]}}

            thing == nil ->
              {:halt,
               {:error,
                [err.("THING \"#{name}\": nothing in #{ctx.pkg}'s target is called that")]}}

            thing.put == nil ->
              {:halt,
               {:error, [err.("#{thing.name} cannot be changed — the target only reads it")]}}

            to == nil ->
              {:halt, {:error, [err.("THING \"#{name}\" needs CHANGE \"<value>\"")]}}

            true ->
              {field, _} = Enum.at(thing.set, 0)
              allowed = enum(thing, field)

              cond do
                allowed != [] and to not in allowed ->
                  {:halt,
                   {:error, [err.("CHANGE \"#{to}\": #{field} ∈ {#{Enum.join(allowed, ", ")}}")]}}

                from != nil and allowed != [] and from not in allowed ->
                  {:halt,
                   {:error,
                    [err.("DIFFERENCE \"#{from}\": #{field} ∈ {#{Enum.join(allowed, ", ")}}")]}}

                true ->
                  w =
                    List.wrap(
                      from != nil && thing.get == nil &&
                        warn.(
                          "DIFFERENCE \"#{from}\" cannot be checked — no way to read #{thing.name}"
                        )
                    ) ++
                      List.wrap(
                        civ.facets["reversibility"] == "irreversible" &&
                          warn.(
                            "#{civ.id} is irreversible in the catalog — PR-04 needs an inverse"
                          )
                      )

                  act = %{
                    thing: thing,
                    field: field,
                    to: to,
                    from: from,
                    civ: civ,
                    facets: Map.merge(civ.facets, facets)
                  }

                  {:cont, {:ok, [act | acc], Enum.filter(w, & &1) ++ warns}}
              end
          end
        end)
        |> case do
          {:ok, acts, warns} -> {:ok, Enum.reverse(acts), warns}
          err -> err
        end
    end
  end

  defp enum(thing, field),
    do: get_in(thing.set, [field, "enum"]) || get_in(thing.fields, [field, "enum"]) || []

  # ── the policy map ──

  defp build(%{trig: t, acts: acts} = st, i, line, ctx) do
    modality = hd(acts).facets["modality"] || "obligatory"
    {sym, cr} = Map.get(@modality, modality, {"O", :obligatory})
    held = if t.held, do: " held #{t.time || "?"}", else: ""

    statement =
      Enum.map_join(acts, " and ", &"#{&1.thing.name} #{&1.field}=#{&1.to}") <>
        " when #{t.thing.name} #{t.kv.field}=#{t.kv.value}#{held}"

    reversible = Enum.all?(acts, &(&1.facets["reversibility"] != "irreversible"))

    consent =
      Enum.find_value(acts, fn a ->
        c = a.facets["consent"]
        c && c != "none" && c
      end)

    facets =
      hd(acts).facets
      |> Enum.reject(fn {k, _} -> k == "modality" end)
      |> Enum.map_join(",", fn {k, v} -> "#{k}=#{v}" end)

    dur =
      if t.held,
        do:
          (case Things.duration(t.time || "") do
             {:ok, d} -> d
             :error -> "0s"
           end),
        else: ""

    acts_data =
      for a <- acts do
        %{
          "thing" => a.thing.name,
          "field" => a.field,
          "to" => a.to,
          "from" => a.from,
          "civ" => a.civ.id,
          "civName" => a.civ.name,
          "put" => a.thing.put.id,
          "get" => a.thing.get && a.thing.get.id,
          "method" => a.thing.put.method,
          "path" => a.thing.put.path,
          "spec" => a.thing.spec,
          "effect" => if(modality == "permitted", do: "relax", else: "tighten")
        }
      end

    %{
      "i" => i,
      "line" => line,
      "sym" => sym,
      "cr_modality" => cr,
      "modality" => modality,
      "modalText" => ExCommonrule.Modality.english(cr),
      "statement" => statement,
      "ref" => "urn:actuator:#{ctx.pkg}##{i}",
      "uuid" => uuid(statement),
      "scope" => "actuator.#{ctx.pkg}",
      "narrative" => st.narrative,
      "pkg" => ctx.pkg,
      "pkg_id" => String.replace(ctx.pkg, "-", "_"),
      "EV" => "CMD_" <> event_name(ctx.pkg),
      "MOD" => ctx.mod,
      "reversible" => reversible,
      "consent" => consent,
      "gate" => modality == "permitted" or consent != nil,
      "forbidden" => modality == "forbidden",
      "permitted" => modality == "permitted",
      "necessary" => modality == "necessary",
      "obligatory" => modality == "obligatory",
      "facets" => facets,
      "trig" => %{
        "thing" => t.thing.name,
        "field" => t.kv.field,
        "value" => t.kv.value,
        "kv" => "#{t.kv.field}=#{t.kv.value}",
        "lit" => if(t.kv.type == "boolean", do: t.kv.value, else: "\"#{t.kv.value}\""),
        "held" => t.held,
        "time" => t.time || "",
        "dur" => dur
      },
      "acts" => acts_data,
      "justified" =>
        Enum.map(acts, &"civ:#{&1.civ.id}") ++
          Enum.map(acts, &"spec:#{&1.thing.put.method} #{&1.thing.put.path}") ++
          ["civ-facets:#{facets}"]
    }
  end

  @doc "The event name of a package: `two-lamps` → `TWO_LAMPS`."
  @spec event_name(String.t()) :: String.t()
  def event_name(pkg), do: pkg |> String.upcase() |> String.replace(~r/[^A-Z0-9]+/, "_")

  # A deterministic uuid of the statement, version 4 nibble and variant 8 as the prototype wrote.
  defp uuid(statement) do
    <<a::binary-8, b::binary-4, _::binary-1, c::binary-3, _::binary-1, d::binary-3, e::binary-12,
      _::binary>> =
      :crypto.hash(:sha256, statement) |> Base.encode16(case: :lower)

    "#{a}-#{b}-4#{c}-8#{d}-#{e}"
  end
end
