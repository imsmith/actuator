defmodule Actuator.Authoring.Repl do
  @moduledoc """
  The prompt line under each pane: one line of that pane's language, placed
  where it belongs in the record.

      api     /t/NAME · field NAME [TYPE] [mandatory] · drop NAME · target SPEC
      model   namespace NS (for the pane's module) · import MODULE · module NAME (a new one)
      action  transition NAME { in {P r} out {Q $r} } · guard STEP {EXPR}
      ide     target SPEC · import MODULE · when …, or any handler statement
  """

  alias Actuator.Authoring.Loop

  @doc "Evaluates one prompt line for a pane (`api`, `model:<module>`, `action`, `ide`)."
  @spec eval(Loop.t(), String.t(), String.t()) :: Loop.t()
  def eval(%Loop{record: r} = loop, pane, line) do
    t = String.trim(line)

    cond do
      t == "" ->
        loop

      m = Regex.run(~r/^target\s+([\w-]+)$/, t) ->
        name = Enum.at(m, 1)

        if Map.has_key?(loop.catalog.specs, name),
          do:
            Loop.derive(%{loop | record: %{r | target: name}}) |> Loop.bus(pane, "target #{name}"),
          else:
            Loop.bus(
              loop,
              pane,
              "no spec #{name} in the catalog: #{Enum.map_join(Map.keys(loop.catalog.specs), ", ", & &1)}"
            )

      m = Regex.run(~r/^import\s+([\w.-]+)$/, t) ->
        name = Enum.at(m, 1)

        if Map.has_key?(loop.catalog.modules, name),
          do:
            Loop.derive(%{loop | record: %{r | imports: Enum.uniq(r.imports ++ [name])}})
            |> Loop.bus(pane, "import #{name}"),
          else:
            Loop.bus(
              loop,
              pane,
              "no module #{name}: #{Enum.map_join(Enum.sort(Map.keys(loop.catalog.modules)), ", ", & &1)}"
            )

      String.starts_with?(pane, "api") ->
        api(loop, t)

      String.starts_with?(pane, "model") ->
        model(loop, pane, t)

      pane == "action" ->
        action(loop, t)

      pane == "ide" ->
        ide(loop, t)

      true ->
        Loop.bus(loop, pane, "no prompt for #{pane}")
    end
  end

  defp api(%Loop{record: r} = loop, t) do
    cond do
      m = Regex.run(~r/^(?:POST\s+)?\/t\/([a-z][a-z0-9-]*)$/, t) ->
        name = Enum.at(m, 1)

        Loop.derive(%{loop | record: %{r | name: name, inbound: "/t/#{name}"}})
        |> Loop.bus("api", "/t/#{name}")

      m = Regex.run(~r/^field\s+([\w-]+)\s*([\w:.-]+)?(?:\s+(mandatory|required))?$/, t) ->
        [_, name | rest] = m
        type = Enum.at(rest, 0) |> blank("string")
        mandatory = Enum.at(rest, 1) != nil and Enum.at(rest, 1) != ""
        type = if mandatory, do: type <> "; mandatory true", else: type
        fields = Enum.reject(r.fields, &(elem(&1, 0) == name)) ++ [{name, type}]
        Loop.derive(%{loop | record: %{r | fields: fields}}) |> Loop.bus("api", "field #{name}")

      m = Regex.run(~r/^drop\s+([\w-]+)$/, t) ->
        name = Enum.at(m, 1)

        Loop.derive(%{
          loop
          | record: %{r | fields: Enum.reject(r.fields, &(elem(&1, 0) == name))}
        })
        |> Loop.bus("api", "drop #{name}")

      true ->
        Loop.bus(
          loop,
          "api",
          "api prompt: /t/NAME · field NAME [TYPE] [mandatory] · drop NAME · target SPEC"
        )
    end
  end

  defp model(%Loop{record: r} = loop, pane, t) do
    module = pane |> String.split(":", parts: 2) |> Enum.at(1) |> blank(r.name)

    cond do
      m = Regex.run(~r/^module\s+([a-z][\w.-]*)$/, t) ->
        name = Enum.at(m, 1)

        cond do
          name == r.name ->
            Loop.bus(loop, pane, "#{name} is this package's module")

          Map.has_key?(loop.catalog.modules, name) ->
            Loop.bus(loop, pane, "#{name} exists: import #{name}")

          true ->
            source = "module #{name} {\n  namespace \"urn:#{name}\";\n  prefix #{name};\n}\n"
            catalog = %{loop.catalog | modules: Map.put(loop.catalog.modules, name, source)}

            Loop.derive(%{
              loop
              | catalog: catalog,
                record: %{r | imports: Enum.uniq(r.imports ++ [name])}
            })
            |> Loop.bus(pane, "module #{name}: new, imported, yours to edit")
        end

      m = Regex.run(~r/^namespace\s+([A-Za-z]\w*)$/, t) ->
        ns = Enum.at(m, 1) |> String.upcase()

        Loop.derive(%{loop | record: %{r | namespaces: Map.put(r.namespaces, module, ns)}})
        |> Loop.bus(pane, "namespace #{module} → #{ns}")

      m =
          Regex.run(
            ~r/^leaf\s+([\w-]+)\s*\{\s*type\s+([\w:.-]+)\s*;?\s*(mandatory\s+true\s*;?)?\s*\}?$/,
            t
          ) ->
        [_, name, type | rest] = m
        type = if Enum.at(rest, 0) not in [nil, ""], do: type <> "; mandatory true", else: type

        Loop.derive(%{
          loop
          | record: %{r | fields: Enum.reject(r.fields, &(elem(&1, 0) == name)) ++ [{name, type}]}
        })
        |> Loop.bus(pane, "leaf #{name}")

      true ->
        Loop.bus(
          loop,
          pane,
          "model prompt: namespace NS · import MODULE · module NAME (new) · leaf NAME { type T; }"
        )
    end
  end

  defp action(%Loop{record: r} = loop, t) do
    cond do
      String.starts_with?(t, "transition ") ->
        text =
          t
          |> String.replace(~r/\{\s*in\b/, "{\n  in")
          |> String.replace(~r/\}\s*out\b/, "}\n  out")
          |> String.replace(~r/\}\s*guard\b/, "}\n  guard")
          |> String.replace(~r/\}\s*\}$/, "}\n}")

        Loop.derive(%{loop | record: %{r | transitions: r.transitions ++ [text]}})
        |> Loop.bus("action", hd(String.split(t)) <> " " <> Enum.at(String.split(t), 1))

      m = Regex.run(~r/^guard\s+(\S+)\s+\{(.*)\}$/, t) ->
        [_, step, expr] = m
        cpn = loop.buffers["cpn"]

        case Regex.run(
               ~r/transition #{Regex.escape(step)} \{\n  in  \{[^}]*\}\n(  guard \{local \{[^\n]*\}\}\n)?/,
               cpn,
               return: :index
             ) do
          nil ->
            Loop.bus(loop, "action", "no transition #{step}")

          [{a, len} | rest] ->
            {ga, gl} =
              case rest do
                [{s, l}] when s >= 0 -> {s, l}
                _ -> {a + len, 0}
              end

            new =
              binary_part(cpn, 0, ga) <>
                "  guard {local {#{expr}}}\n" <>
                binary_part(cpn, ga + gl, byte_size(cpn) - ga - gl)

            Loop.edited(loop, "cpn", new)
        end

      true ->
        Loop.bus(
          loop,
          "action",
          "action prompt: transition NAME { in {P r} out {Q $r} } · guard STEP {EXPR}"
        )
    end
  end

  defp ide(%Loop{} = loop, t) do
    rule = loop.buffers["rule"]
    lines = String.split(rule, "\n")

    cond do
      Regex.match?(~r/^when\b/, t) ->
        k = max(length(lines) - 2, 0)
        Loop.edited(loop, "rule", Enum.join(List.insert_at(lines, k, "\n  #{t} {\n  }"), "\n"))

      t == "revert" ->
        Loop.bus(loop, "ide", "the revert handler is derived from the tighten steps")

      Regex.match?(~r/^(\[|set |let |log |if |demand |assert |done$)/, t) ->
        case Enum.find_index(
               lines,
               &Regex.match?(~r/^\s*when\s+[A-Z][A-Z0-9_]*(\s+for\s+\S+)?\s*\{/, &1)
             ) do
          nil ->
            Loop.bus(loop, "ide", "no handler to put that in")

          i ->
            close = Enum.find_index(Enum.drop(lines, i + 1), &(&1 == "  }"))
            at = if close, do: i + 1 + close, else: length(lines) - 1
            Loop.edited(loop, "rule", Enum.join(List.insert_at(lines, at, "    " <> t), "\n"))
        end

      true ->
        Loop.bus(
          loop,
          "ide",
          "#{hd(String.split(t))}: say it as a sentence, or target SPEC · import MODULE · when EVENT · a handler statement"
        )
    end
  end

  defp blank(nil, default), do: default
  defp blank("", default), do: default
  defp blank(v, _), do: v
end
