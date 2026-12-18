defmodule Actuator.Authoring.Document do
  @moduledoc ~S"""
  A policy document: Markdown whose first `#` heading names the policy,
  whose prose is the author's words, and whose fenced blocks declare the
  parts the session derives from.

      ```trigger          one `field: term` per line
      ```term NAME        one YANG `type` statement, verbatim
      ```action NAME      `fire SPEC OPERATION` or `use CATALOG_ACTION`, then any of
                          `snapshot OPERATION`, `effect tighten|relax|observe`, `slot: $field`

  `parse/1` never raises. Anything it cannot read becomes a problem with
  its line number, and every block it can read still counts.
  """

  alias __MODULE__.Action

  defstruct name: nil,
            prose: "",
            trigger: nil,
            cpn: nil,
            terms: %{},
            actions: [],
            scenarios: [],
            scenario_refs: [],
            problems: []

  @type problem :: {pos_integer, String.t()}
  @type t :: %__MODULE__{
          name: String.t() | nil,
          prose: String.t(),
          cpn: String.t() | nil,
          trigger: [{String.t(), String.t()}] | nil,
          terms: %{String.t() => String.t()},
          actions: [Action.t()],
          scenarios: [%{name: String.t(), body: String.t(), line: pos_integer}],
          scenario_refs: [String.t()],
          problems: [problem]
        }

  defmodule Action do
    @moduledoc "One `action` block."
    defstruct name: nil, source: nil, slots: %{}, snapshot: nil, effect: "observe", line: 0

    @type t :: %__MODULE__{
            name: String.t(),
            source: {:fire, String.t(), String.t()} | {:use, String.t()},
            slots: %{String.t() => String.t()},
            snapshot: String.t() | nil,
            effect: String.t(),
            line: pos_integer
          }
  end

  @doc "Parses a policy document."
  @spec parse(String.t()) :: t
  def parse(markdown) when is_binary(markdown) do
    lines = markdown |> String.split("\n") |> Enum.with_index(1)
    scan(lines, %__MODULE__{}, [])
  end

  # ponytail: line-based fence scanner; a Markdown parser when prose needs more than a heading and paragraphs
  defp scan([], doc, prose) do
    %{
      doc
      | prose: prose |> Enum.reverse() |> Enum.join("\n") |> String.trim(),
        problems: Enum.reverse(doc.problems)
    }
  end

  defp scan([{"```" <> info, line} | rest], doc, prose) do
    case take_fence(rest, []) do
      {:ok, body, rest} ->
        scan(rest, block(doc, String.trim(info), body, line), prose)

      :unterminated ->
        scan([], problem(doc, line, "fence opened at line #{line} is not closed"), prose)

      {:unterminated, rest} ->
        scan(rest, problem(doc, line, "fence opened at line #{line} is not closed"), prose)
    end
  end

  defp scan([{"# " <> title, _} | rest], %{name: nil} = doc, prose),
    do: scan(rest, %{doc | name: String.trim(title)}, prose)

  defp scan([{text, _} | rest], doc, prose), do: scan(rest, doc, [text | prose])

  defp take_fence([], _acc), do: :unterminated

  # A fence line with an info string inside an open fence is the next block's
  # header: the open fence was never closed. Hand that line back unconsumed.
  defp take_fence([{"```" <> info, _} = header | rest], acc) do
    if String.trim(info) == "",
      do: {:ok, Enum.reverse(acc), rest},
      else: {:unterminated, [header | rest]}
  end

  defp take_fence([{text, line} | rest], acc), do: take_fence(rest, [{text, line} | acc])

  defp block(doc, "cpn", body, _line) when is_nil(doc.cpn),
    do: %{doc | cpn: Enum.map_join(body, "\n", &elem(&1, 0)) <> "\n"}

  defp block(doc, "trigger", body, _line) when is_nil(doc.trigger) do
    fields = for {text, _} <- body, [f, t] <- [split_pair(text)], do: {f, t}
    %{doc | trigger: fields}
  end

  defp block(doc, "trigger", _body, line),
    do: problem(doc, line, "a second trigger block; the first one stands")

  defp block(doc, "term " <> name, body, _line) do
    text = body |> Enum.map(&elem(&1, 0)) |> Enum.join("\n") |> String.trim()
    %{doc | terms: Map.put(doc.terms, String.trim(name), text)}
  end

  defp block(doc, "action " <> name, body, line) do
    name = String.trim(name)

    case parse_action(name, body, line) do
      {:ok, action, problems} ->
        %{
          doc
          | actions: doc.actions ++ [action],
            problems: Enum.reverse(problems) ++ doc.problems
        }

      {:error, msg} ->
        problem(doc, line, msg)
    end
  end

  defp block(doc, "scenario " <> name, body, line) do
    text = body |> Enum.map(&elem(&1, 0)) |> Enum.join("\n") |> String.trim_trailing()
    %{doc | scenarios: doc.scenarios ++ [%{name: String.trim(name), body: text, line: line}]}
  end

  defp block(doc, "scenarios", body, _line) do
    refs = for {text, _} <- body, stem = String.trim(text), stem != "", do: stem
    %{doc | scenario_refs: doc.scenario_refs ++ refs}
  end

  defp block(doc, info, _body, line) do
    kind = info |> String.split() |> List.first() || ""
    problem(doc, line, "block kind #{kind} is not trigger, term, action, scenario or scenarios")
  end

  @doc """
  Parses an action body given as text, as a `use` expansion of a catalog
  action does. Returns the action or the problem message.
  """
  @spec action_from_text(String.t(), String.t(), pos_integer) ::
          {:ok, Action.t(), [problem]} | {:error, String.t()}
  def action_from_text(name, text, line) do
    body = text |> String.split("\n") |> Enum.with_index(line)
    parse_action(name, body, line)
  end

  defp parse_action(name, body, line) do
    body = Enum.reject(body, fn {text, _} -> String.trim(text) == "" end)

    with [{first, _} | slot_lines] <- body,
         {:ok, source} <- action_source(first) do
      {action, problems} =
        Enum.reduce(slot_lines, {%Action{name: name, source: source, line: line}, []}, fn {text,
                                                                                           l},
                                                                                          {a,
                                                                                           probs} ->
          case action_line(text) do
            {:slot, slot, field} -> {%{a | slots: Map.put(a.slots, slot, field)}, probs}
            {:snapshot, op} -> {%{a | snapshot: op}, probs}
            {:effect, word} -> {%{a | effect: word}, probs}
            :error -> {a, [{l, "slot line #{l} is not slot: $field"} | probs]}
          end
        end)

      {:ok, action, problems}
    else
      _ -> {:error, "action #{name} needs a first line fire SPEC OPERATION or use CATALOG_ACTION"}
    end
  end

  # `snapshot OP`, `effect WORD`, or `slot: $field`
  defp action_line(text) do
    case String.split(String.trim(text)) do
      ["snapshot" | [_ | _] = words] ->
        op = Enum.join(words, " ")
        {:snapshot, op}

      ["effect", word] ->
        {:effect, word}

      _ ->
        case Regex.run(~r/^\s*([\w-]+)\s*:\s*\$([\w-]+)\s*$/, text) do
          [_, slot, field] ->
            {:slot, slot, field}

          nil ->
            case Regex.run(~r/^([\w-]+):\s*("[^"]*")$/, text) do
              [_, slot, literal] -> {:slot, slot, literal}
              nil -> :error
            end
        end
    end
  end

  defp action_source(text) do
    case String.split(String.trim(text)) do
      ["fire", spec | [_ | _] = words] -> {:ok, {:fire, spec, Enum.join(words, " ")}}
      ["use", catalog_action] -> {:ok, {:use, catalog_action}}
      _ -> :error
    end
  end

  defp split_pair(text) do
    case String.split(text, ":", parts: 2) do
      [f, t] when t != "" -> [String.trim(f), String.trim(t)]
      _ -> nil
    end
  end

  defp problem(doc, line, msg), do: %{doc | problems: [{line, msg} | doc.problems]}
end
