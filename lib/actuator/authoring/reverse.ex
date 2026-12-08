defmodule Actuator.Authoring.Reverse do
  @moduledoc """
  The reverse derivations: the action model speaks and the rule follows
  (`cpn_to_rule/3`), the rule speaks and the vocabulary follows
  (`rule_to_vocab/3`), the inbound spec speaks and the package follows
  (`apply_inbound_spec/2`).
  """

  alias Actuator.Authoring.{Derive2, Policy, Rule}
  alias Actuator.Authoring.Vocabulary.Things

  @method_civ %{
    "put" => "OBJECT.EDIT",
    "patch" => "OBJECT.EDIT",
    "post" => "OBJECT.CREATE",
    "delete" => "OBJECT.DELETE"
  }

  @type lint :: %{line: non_neg_integer, msg: String.t(), sev: :err}

  @doc "cpn-spec text plus bindings rows → the rule text."
  @spec cpn_to_rule(String.t(), String.t(), %{
          pkg: String.t(),
          mod: String.t(),
          things: [Things.thing()]
        }) ::
          {:ok, String.t()} | {:error, [lint]}
  def cpn_to_rule(cpn, bindings, ctx) do
    with {:ok, rows} <- rows(bindings),
         {:ok, nets} <- nets(cpn, ctx) do
      leaves = Enum.flat_map(ctx.things, &[&1.name | Map.keys(&1.fields)])
      ev = "CMD_" <> Policy.event_name(ctx.pkg)

      {out, revs, lints, _sets} =
        Enum.reduce(nets, {[], [], [], MapSet.new()}, fn net, {out, revs, lints, sets} ->
          title =
            "  when #{net.event}#{if net.dwell, do: " for #{net.dwell}", else: ""} {" <>
              if(net.note, do: "   ; #{net.note}", else: "")

          by_in = Enum.group_by(net.trans, & &1.in)

          {{body, revs, lints, sets}, open, _seen} =
            walk(
              "inbox",
              by_in,
              MapSet.new(),
              [],
              {[], revs, lints, sets},
              net,
              rows,
              leaves,
              ctx
            )

          {body, _} = close_to(body, open, 0)

          {out ++ ["", title] ++ body ++ ["  }"], revs, lints, sets}
        end)

      case lints do
        [] ->
          revert =
            if revs == [],
              do: [],
              else: ["", "  when #{ev}_REVERT {"] ++ Enum.map(revs, &"    #{&1}") ++ ["  }"]

          text =
            Enum.join(
              ["rule #{ctx.pkg} {", "  context actuator.#{String.replace(ctx.pkg, "-", "_")}"] ++
                out ++ revert ++ ["}", ""],
              "\n"
            )

          {:ok, text}

        _ ->
          {:error, lints}
      end
    end
  end

  # Depth-first from a place: each transition becomes a command under the ifs its guard names.
  defp walk(place, by_in, seen, open, acc, net, rows, leaves, ctx) do
    Enum.reduce(Map.get(by_in, place, []), {acc, open, seen}, fn tr,
                                                                 {{lines, revs, lints, sets},
                                                                  open, seen} ->
      if MapSet.member?(seen, tr.name) do
        {{lines, revs, lints, sets}, open, seen}
      else
        seen = MapSet.put(seen, tr.name)

        guard_conds =
          if tr.guard,
            do: tr.guard |> String.split(~r/\s*&&\s*(?![^(]*\))/) |> Enum.map(&un_tcl/1),
            else: []

        conds = guard_conds ++ Enum.map(tr.notes, &un_tcl/1)

        common = common_prefix_len(open, conds)
        {lines, open} = close_to(lines, open, common)

        {lines, open} =
          Enum.reduce(Enum.drop(conds, common), {lines, open}, fn c, {lines, open} ->
            {lines ++ [String.duplicate("  ", 2 + length(open)) <> "if #{c} {"], open ++ [c]}
          end)

        ind = String.duplicate("  ", 2 + length(open))
        row = Enum.find(rows, &(&1.transition == tr.name))

        {lines, revs, lints, sets} =
          cond do
            row ->
              args =
                for {_slot, v} <- row.slots do
                  v = String.replace(v, ~r/^"|"$/, "")

                  cond do
                    v in leaves -> "?" <> v
                    MapSet.member?(sets, v) -> "$" <> v
                    Regex.match?(~r/^(true|false|\d+)$/, v) -> v
                    true -> "\"#{v}\""
                  end
                end

              cmd =
                "[#{ctx.mod}::#{row.operation_id}#{if args == [], do: "", else: " " <> Enum.join(args, " ")}]"

              nm = String.replace(tr.name, ~r/-\d+$/, "")

              {lines, sets} =
                if row.effect == "observe" and nm != row.operation_id,
                  do: {lines ++ ["#{ind}set #{nm} = #{cmd}"], MapSet.put(sets, nm)},
                  else: {lines ++ ["#{ind}#{cmd}"], sets}

              revs =
                if row.snapshot_operation_id && row.effect == "tighten" do
                  thing = args |> List.first("") |> String.replace(~r/^\?/, "")
                  prior = Enum.find(sets, &String.ends_with?(&1, "_" <> thing))

                  inv_args =
                    args
                    |> Enum.with_index()
                    |> Enum.map(fn {a, k} -> if k > 0 and prior, do: "$" <> prior, else: a end)

                  inv =
                    "[#{ctx.mod}::#{row.operation_id}#{if inv_args == [], do: "", else: " " <> Enum.join(inv_args, " ")}]"

                  if inv in revs, do: revs, else: revs ++ [inv]
                else
                  revs
                end

              {lines, revs, lints, sets}

            String.starts_with?(tr.name, "refuse") ->
              {lines ++ ["#{ind}log \"#{net.note || "¬P " <> net.event}\"", "#{ind}done"], revs,
               lints, sets}

            true ->
              {lines, revs,
               lints ++
                 [
                   %{
                     line: tr.line,
                     msg:
                       "transition #{tr.name}: no bindings row — add \"#{tr.name} <spec> <operation> tighten|observe <snapshot|-> 10000 {slot field …}\"",
                     sev: :err
                   }
                 ], sets}
          end

        if tr.out && tr.out != "done" do
          {{lines, revs, lints, sets}, open, seen} =
            walk(tr.out, by_in, seen, open, {lines, revs, lints, sets}, net, rows, leaves, ctx)

          {{lines, revs, lints, sets}, open, seen}
        else
          {lines, open} = close_to(lines, open, 0)
          {{lines, revs, lints, sets}, open, seen}
        end
      end
    end)
  end

  defp common_prefix_len(a, b),
    do: Enum.zip(a, b) |> Enum.take_while(fn {x, y} -> x == y end) |> length()

  defp close_to(lines, open, n) when length(open) <= n, do: {lines, open}

  defp close_to(lines, open, n) do
    open = Enum.drop(open, -1)
    close_to(lines ++ [String.duplicate("  ", 2 + length(open)) <> "}"], open, n)
  end

  defp un_tcl(e) do
    e
    |> String.replace(~r/\$r\((\w+)\)/, "?\\1")
    |> String.replace(~r/\s+eq\s+/, " == ")
    |> String.replace(~r/\s+ne\s+/, " != ")
    |> String.replace(~r/\s*\|\|\s*/, " or ")
    |> String.replace(~r/!\(([^)]*)\)/, "not (\\1)")
  end

  defp rows(text) do
    case ExCpn.Tcl.commands(text) do
      {:ok, cmds} ->
        cmds
        |> Enum.reduce_while({:ok, []}, fn
          %{words: [t, spec, op, effect, snap, timeout, slots | _], line: n}, {:ok, rows} ->
            with {:ok, ws} <- ExCpn.Tcl.words(slots),
                 {ms, ""} <- Integer.parse(timeout) do
              row = %{
                transition: t,
                spec: spec,
                operation_id: op,
                effect: effect,
                snapshot_operation_id: if(snap == "-", do: nil, else: snap),
                timeout_ms: ms,
                slots: ws |> Enum.chunk_every(2, 2, :discard) |> Enum.map(fn [s, f] -> {s, f} end)
              }

              {:cont, {:ok, [row | rows]}}
            else
              _ ->
                {:halt,
                 {:error,
                  [
                    %{
                      line: n,
                      msg:
                        "bindings row #{t}: timeout_ms must be an integer and slots a Tcl list",
                      sev: :err
                    }
                  ]}}
            end

          %{words: words, line: n}, _ ->
            {:halt,
             {:error,
              [
                %{
                  line: n,
                  msg:
                    "bindings row #{List.first(words)}: TRANSITION SPEC OPERATION EFFECT SNAPSHOT|- TIMEOUT_MS {slot field …}",
                  sev: :err
                }
              ]}}
        end)
        |> case do
          {:ok, rows} -> {:ok, Enum.reverse(rows)}
          err -> err
        end

      {:error, {line, msg}} ->
        {:error, [%{line: line, msg: "bindings: #{msg}", sev: :err}]}
    end
  end

  # The net sections: `# when EV [for D] [; note]`, places, transitions.
  defp nets(cpn, ctx) do
    lines = cpn |> String.split("\n") |> Enum.with_index(1)
    ev = "CMD_" <> Policy.event_name(ctx.pkg)

    {nets, cur, lints} =
      Enum.reduce(lines, {[], nil, []}, fn {raw, n}, {nets, cur, lints} ->
        t = String.trim(raw)

        cond do
          m = Regex.run(~r/^#\s*when\s+([A-Z][A-Z0-9_]*)(?:\s+for\s+(\S+))?(?:\s*;\s*(.*))?$/, t) ->
            net = %{
              event: Enum.at(m, 1),
              dwell: blank(Enum.at(m, 2)),
              note: blank(Enum.at(m, 3)),
              trans: [],
              line: n
            }

            {push(nets, cur), net, lints}

          m = Regex.run(~r/^transition\s+(\S+)\s*\{/, t) ->
            cur = cur || %{event: ev, dwell: nil, note: nil, trans: [], line: n}
            tr = %{name: Enum.at(m, 1), in: nil, out: nil, guard: nil, notes: [], line: n}
            {nets, %{cur | trans: cur.trans ++ [tr]}, lints}

          in_tr?(cur) and Regex.match?(~r/^(in|out)\s+\{\S+/, t) ->
            [_, k, v] = Regex.run(~r/^(in|out)\s+\{(\S+)/, t)
            key = String.to_existing_atom(k)
            {nets, update_last(cur, &Map.put(&1, key, v)), lints}

          in_tr?(cur) and String.starts_with?(t, "# if ") ->
            note = String.replace_prefix(t, "# if ", "")
            {nets, update_last(cur, &%{&1 | notes: &1.notes ++ [note]}), lints}

          in_tr?(cur) and Regex.match?(~r/^guard\s+\{local\s+\{(.*)\}\}$/, t) ->
            [_, g] = Regex.run(~r/^guard\s+\{local\s+\{(.*)\}\}$/, t)
            {nets, update_last(cur, &%{&1 | guard: g}), lints}

          t == "" or t == "}" or String.starts_with?(t, "#") or
              Regex.match?(~r/^(cpn-spec|yang|place)\b/, t) ->
            {nets, cur, lints}

          true ->
            {nets, cur,
             lints ++
               [
                 %{
                   line: n,
                   msg:
                     "#{hd(String.split(t))}: not cpn-spec (place, transition, guard, in, out)",
                   sev: :err
                 }
               ]}
        end
      end)

    nets = push(nets, cur)

    missing =
      for net <- nets,
          tr <- net.trans,
          tr.in == nil or tr.out == nil,
          do: %{
            line: tr.line,
            msg: "transition #{tr.name}: needs in {place r} and out {place $r}",
            sev: :err
          }

    case lints ++ missing do
      [] when nets != [] -> {:ok, nets}
      [] -> {:error, [%{line: 0, msg: "no net", sev: :err}]}
      lints -> {:error, lints}
    end
  end

  defp in_tr?(cur), do: cur != nil and cur.trans != []
  defp push(nets, nil), do: nets
  defp push(nets, cur), do: nets ++ [cur]
  defp update_last(cur, f), do: %{cur | trans: List.update_at(cur.trans, -1, f)}
  defp blank(nil), do: nil
  defp blank(""), do: nil
  defp blank(v), do: v

  @doc "The rule speaks: one vocabulary line per handler, keeping the old lines' comments where the code is unchanged."
  @spec rule_to_vocab(String.t(), [String.t()], %{things: [Things.thing()]}) ::
          {:ok, [String.t()]} | {:error, lint}
  def rule_to_vocab(text, old_lines, ctx) do
    doc = Rule.parse(text)
    things = ctx.things

    lines =
      doc.handlers
      |> Enum.reject(&String.ends_with?(&1.event, "_REVERT"))
      |> Enum.with_index()
      |> Enum.flat_map(fn {h, k} ->
        old = Enum.at(old_lines, k, "")

        trig =
          h.conds
          |> Enum.map(&Regex.run(~r/^\?(\w+)\s*==\s*(.+)$/, &1))
          |> Enum.find_value(fn
            [_, f, v] ->
              if t = Enum.find(things, &Map.has_key?(&1.fields, f)),
                do: {t, f, String.replace(v, ~r/^"|"$/, "")}

            _ ->
              nil
          end)

        case trig do
          nil ->
            []

          {thing, f, v} ->
            acts =
              for c <- h.cmds,
                  b = Enum.find(things, &(&1.put && &1.put.id == c.verb)),
                  b != nil do
                from =
                  c.conds
                  |> Enum.reverse()
                  |> Enum.find_value(fn cond ->
                    case Regex.run(~r/^[$@]\w+\s*==\s*"([^"]+)"/, cond) do
                      [_, from] -> from
                      _ -> nil
                    end
                  end)

                to =
                  c.args
                  |> Enum.find("\"?\"", &String.starts_with?(&1, "\""))
                  |> String.replace("\"", "")

                %{
                  thing: b,
                  to: to,
                  from: from,
                  civ: Map.get(@method_civ, b.put.method, "OBJECT.EDIT")
                }
              end

            cond do
              h.forbidden and acts == [] and old != "" ->
                [old]

              true ->
                act_text =
                  if acts == [],
                    do: ~s(OBJECT.EDIT THING "?" CHANGE "?"),
                    else:
                      Enum.map_join(
                        acts,
                        " ",
                        &"#{&1.civ} THING \"#{&1.thing.name}\"#{if &1.from, do: " DIFFERENCE \"#{&1.from}\"", else: ""} CHANGE \"#{&1.to}\""
                      )

                mod =
                  cond do
                    h.forbidden -> " [modality=forbidden]"
                    h.demand -> " [modality=permitted]"
                    h.assert -> " [modality=necessary]"
                    true -> ""
                  end

                time = if h.dwell, do: " TIME \"#{spoken(h.dwell)}\"", else: ""

                code =
                  ~s(WHEN THING "#{thing.name}" #{if h.dwell, do: "DIFFERENCE", else: "CHANGE"} "#{f}=#{v}"#{time} #{act_text}#{mod})

                old_code = Rule.code(old) |> String.trim()

                comment =
                  if byte_size(Rule.code(old)) < byte_size(old),
                    do:
                      "   " <>
                        String.trim(
                          binary_part(
                            old,
                            byte_size(Rule.code(old)),
                            byte_size(old) - byte_size(Rule.code(old))
                          )
                        ),
                    else: ""

                [if(old_code == code, do: old, else: code <> comment)]
            end
        end
      end)

    {:ok, lines}
  end

  defp spoken(d) do
    case Regex.run(~r/^(\d+)(ms|s|min|h|d)$/, d) do
      [_, n, u] ->
        "#{n} #{%{"ms" => "ms", "s" => "seconds", "min" => "minutes", "h" => "hours", "d" => "days"}[u]}"

      nil ->
        d
    end
  end

  @doc "The inbound spec speaks: the path names the package, new properties declare trigger fields."
  @spec apply_inbound_spec(String.t(), %{pkg: String.t(), fields: [Derive2.field()]}) ::
          {:ok, %{pkg: String.t(), path: String.t(), new_fields: [{String.t(), String.t()}]}}
          | {:error, lint}
  def apply_inbound_spec(text, %{fields: fields}) do
    case Jason.decode(text) do
      {:error, %Jason.DecodeError{position: pos}} ->
        line = text |> binary_part(0, min(pos, byte_size(text))) |> String.split("\n") |> length()
        {:error, %{line: line, msg: "not JSON at position #{pos}", sev: :err}}

      {:ok, spec} ->
        paths = Map.keys(spec["paths"] || %{})

        case Enum.find_value(paths, &Regex.run(~r/^\/t\/([a-z][a-z0-9-]*)$/, &1)) do
          nil ->
            {:error,
             %{
               line: 0,
               msg: "the listener path is /t/<package-name>: lowercase letters, digits and -",
               sev: :err
             }}

          [path, name] ->
            props = get_in(spec, ["components", "schemas", "trigger", "properties"]) || %{}
            known = Enum.map(fields, & &1.name)

            new_fields =
              for {k, schema} <- Enum.sort(props),
                  k not in known,
                  Regex.match?(~r/^[a-z][\w-]*$/, k) do
                {type, _enums} = Derive2.yang_type(k, schema)
                {k, type}
              end

            {:ok, %{pkg: name, path: path, new_fields: new_fields}}
        end
    end
  end
end
