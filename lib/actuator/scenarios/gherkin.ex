defmodule Actuator.Scenarios.Gherkin do
  @moduledoc """
  A small Gherkin reader and writer (PRD PR-16, PR-11): `Feature`,
  `Scenario`, `Given`/`When`/`Then`/`And`/`But`, `\"\"\"` doc strings,
  `|` tables, `#` comments and `@tags`. No Background, Outline or Rule in
  Release 1. Line based; never raises.
  """

  defmodule Step do
    @moduledoc "One step. `And`/`But` carry the keyword of the step before them."
    defstruct keyword: "Given", text: "", docstring: nil, table: [], line: 0

    @type t :: %__MODULE__{
            keyword: String.t(),
            text: String.t(),
            docstring: String.t() | nil,
            table: [[String.t()]],
            line: pos_integer
          }
  end

  defmodule Scenario do
    @moduledoc "One scenario."
    defstruct name: "", tags: [], steps: [], line: 0

    @type t :: %__MODULE__{
            name: String.t(),
            tags: [String.t()],
            steps: [Step.t()],
            line: pos_integer
          }
  end

  defmodule Feature do
    @moduledoc "One feature file."
    defstruct name: "", tags: [], scenarios: []
    @type t :: %__MODULE__{name: String.t(), tags: [String.t()], scenarios: [Scenario.t()]}
  end

  @keywords ~w(Given When Then And But)

  @doc "Parses a feature file."
  @spec parse(String.t()) :: {:ok, Feature.t()} | {:error, {pos_integer, String.t()}}
  def parse(text) when is_binary(text) do
    lines = text |> String.split("\n") |> Enum.with_index(1)

    case scan(lines, %{feature: nil, scenario: nil, tags: [], last_keyword: "Given"}) do
      {:ok, %{feature: nil}} -> {:error, {1, "no Feature: line"}}
      {:ok, state} -> {:ok, close_scenario(state).feature |> finish()}
      {:error, _} = error -> error
    end
  end

  defp scan([], state), do: {:ok, state}

  defp scan([{raw, line} | rest], state) do
    text = String.trim(raw)

    cond do
      text == "" or String.starts_with?(text, "#") ->
        scan(rest, state)

      String.starts_with?(text, "@") ->
        tags = text |> String.split() |> Enum.map(&String.trim_leading(&1, "@"))
        scan(rest, %{state | tags: state.tags ++ tags})

      String.starts_with?(text, "Feature:") and is_nil(state.feature) ->
        name = text |> String.trim_leading("Feature:") |> String.trim()
        scan(rest, %{state | feature: %Feature{name: name, tags: state.tags}, tags: []})

      String.starts_with?(text, "Feature:") ->
        {:error, {line, "a second Feature: line"}}

      String.starts_with?(text, "Scenario:") and is_nil(state.feature) ->
        {:error, {line, "Scenario: before the Feature: line"}}

      String.starts_with?(text, "Scenario:") ->
        name = text |> String.trim_leading("Scenario:") |> String.trim()
        state = close_scenario(state)

        scan(rest, %{
          state
          | scenario: %Scenario{name: name, tags: state.tags, line: line},
            tags: [],
            last_keyword: "Given"
        })

      String.starts_with?(text, ~s(""")) ->
        {:error, {line, "a doc string must follow a step"}}

      String.starts_with?(text, "|") ->
        {:error, {line, "a table must follow a step"}}

      true ->
        case step(text, line, state) do
          {:ok, step, keyword} -> take_attachments(rest, step, %{state | last_keyword: keyword})
          error -> error
        end
    end
  end

  defp step(text, line, state) do
    case String.split(text, " ", parts: 2) do
      [kw, body] when kw in @keywords ->
        keyword = if kw in ["And", "But"], do: state.last_keyword, else: kw

        cond do
          is_nil(state.feature) -> {:error, {line, "a step before the Feature: line"}}
          is_nil(state.scenario) -> {:error, {line, "a step before any Scenario:"}}
          true -> {:ok, %Step{keyword: keyword, text: String.trim(body), line: line}, keyword}
        end

      _ ->
        {:error, {line, "not a step: #{text}"}}
    end
  end

  # A doc string or table directly after a step belongs to it.
  defp take_attachments([{raw, _} | rest] = lines, step, state) do
    text = String.trim(raw)

    cond do
      String.starts_with?(text, ~s(""")) ->
        indent = byte_size(raw) - byte_size(String.trim_leading(raw))
        {body, rest} = docstring(rest, indent, [])
        take_attachments(rest, %{step | docstring: body}, state)

      String.starts_with?(text, "|") ->
        row = text |> String.trim("|") |> String.split("|") |> Enum.map(&String.trim/1)
        take_attachments(rest, %{step | table: step.table ++ [row]}, state)

      text == "" ->
        take_attachments(rest, step, state)

      true ->
        scan(lines, add_step(state, step))
    end
  end

  defp take_attachments([], step, state), do: scan([], add_step(state, step))

  defp docstring([], _indent, acc), do: {acc |> Enum.reverse() |> Enum.join("\n"), []}

  defp docstring([{raw, _} | rest], indent, acc) do
    if String.starts_with?(String.trim(raw), ~s(""")) do
      {acc |> Enum.reverse() |> Enum.join("\n"), rest}
    else
      docstring(rest, indent, [dedent(raw, indent) | acc])
    end
  end

  defp dedent(raw, indent) do
    leading = byte_size(raw) - byte_size(String.trim_leading(raw))
    binary_part(raw, min(indent, leading), byte_size(raw) - min(indent, leading))
  end

  defp add_step(%{scenario: s} = state, step),
    do: %{state | scenario: %{s | steps: s.steps ++ [step]}}

  defp close_scenario(%{scenario: nil} = state), do: state

  defp close_scenario(%{feature: f, scenario: s} = state),
    do: %{state | feature: %{f | scenarios: f.scenarios ++ [s]}, scenario: nil}

  defp finish(%Feature{} = f), do: f

  @doc "Writes a feature with the given scenarios, the inverse of `parse/1`."
  @spec encode(String.t(), [Scenario.t()]) :: String.t()
  def encode(feature_name, scenarios) do
    "Feature: #{feature_name}\n" <>
      Enum.map_join(scenarios, "", fn %Scenario{} = s ->
        tags =
          if s.tags == [], do: "", else: "  " <> Enum.map_join(s.tags, " ", &("@" <> &1)) <> "\n"

        "\n" <> tags <> "  Scenario: #{s.name}\n" <> Enum.map_join(s.steps, "", &encode_step/1)
      end)
  end

  defp encode_step(%Step{} = step) do
    doc =
      case step.docstring do
        nil -> ""
        text -> ~s(      """\n) <> indent(text, "      ") <> ~s(\n      """\n)
      end

    table =
      Enum.map_join(step.table, "", fn row -> "      | " <> Enum.join(row, " | ") <> " |\n" end)

    "    #{step.keyword} #{step.text}\n" <> doc <> table
  end

  defp indent(text, prefix),
    do: text |> String.split("\n") |> Enum.map_join("\n", &(prefix <> &1))
end
