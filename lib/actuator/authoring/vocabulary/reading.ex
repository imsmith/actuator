defmodule Actuator.Authoring.Vocabulary.Reading do
  @moduledoc """
  Tightening: an utterance becomes vocabulary lines through the reading
  patterns (`pattern => template`, first match wins; `{x}` is a slot). A
  slot's text is resolved against the target's things: `{x.thing}`,
  `{x.kv}`, `{x.dur}`, `{x.civ}`, `{x.to}`, `{x.from}`; `{modality}` comes
  from never/may/always. A clause that names no thing means the last thing
  spoken of, which carries across utterances.
  """

  alias Actuator.Authoring.Vocabulary.{Civ, Things}

  @type rule :: %{re: Regex.t(), slots: [String.t()], template: String.t(), line: pos_integer}
  @type ctx :: %{
          reading: [rule],
          civ: Civ.t(),
          things: [Things.thing()],
          last_thing: Things.thing() | nil
        }
  @type result :: {:ok, String.t()} | {:hint, String.t()}

  @doc "Parses reading text. `;` lines are comments."
  @spec parse(String.t()) :: {:ok, [rule]} | {:error, {pos_integer, String.t()}}
  def parse(text) do
    text
    |> String.split("\n")
    |> Enum.with_index(1)
    |> Enum.reject(fn {l, _} ->
      String.trim(l) == "" or String.starts_with?(String.trim(l), ";")
    end)
    |> Enum.reduce_while({:ok, []}, fn {l, n}, {:ok, acc} ->
      case String.split(l, "=>", parts: 2) do
        [pattern, template] ->
          slots = Regex.scan(~r/\{(\w+)\}/, pattern) |> Enum.map(fn [_, s] -> s end)

          body =
            pattern
            |> String.trim()
            |> String.replace(~r/[.*+^$\\\]\[]/, fn m -> "\\" <> m end)
            |> String.replace(~r/\((?!\?)/, "(?:")
            |> String.replace(~r/\{\w+\}/, "(.+?)")

          case Regex.compile("^" <> body <> "$", "i") do
            {:ok, re} ->
              {:cont,
               {:ok, [%{re: re, slots: slots, template: String.trim(template), line: n} | acc]}}

            {:error, {msg, _}} ->
              {:halt, {:error, {n, to_string(msg)}}}
          end

        _ ->
          {:halt, {:error, {n, "pattern => template"}}}
      end
    end)
    |> case do
      {:ok, rules} -> {:ok, Enum.reverse(rules)}
      err -> err
    end
  end

  @doc "One result per sentence, and the context with the last thing spoken of."
  @spec tighten(String.t(), ctx) :: {[result], ctx}
  def tighten(utterance, ctx) do
    utterance
    |> String.split(~r/(?<=[.;!?])\s+|\n+/, trim: true)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.flat_map_reduce(ctx, &sentence/2)
  end

  defp sentence(s0, ctx) do
    s = String.replace(s0, ~r/[.!?]$/, "")

    case Enum.find_value(ctx.reading, fn r -> if m = Regex.run(r.re, s), do: {r, tl(m)} end) do
      nil ->
        {[{:hint, "could not read: \"#{s0}\" — no reading pattern matches"}], ctx}

      {rule, captures} ->
        slots = Enum.zip(rule.slots, captures)
        # clauses first, so the thing they name is what an `act` with no thing refers to
        {acts, clauses} = Enum.split_with(slots, fn {n, _} -> n == "act" end)

        {props, ctx} =
          Enum.map_reduce(clauses ++ acts, ctx, fn {n, text}, ctx ->
            {p, ctx} = slot_props(text, n == "act", ctx)
            {{n, p}, ctx}
          end)

        props = Map.new(props)
        modality = modality(s)

        line =
          rule.template
          |> String.replace(
            "{modality}",
            if(modality == "obligatory", do: "", else: "[modality=#{modality}]")
          )
          |> then(fn t ->
            Regex.replace(~r/\{(\w+)(?:\.(\w+))?\}/, t, fn whole, n, p ->
              case props[n] do
                nil -> whole
                pr -> Map.get(pr, p, "")
              end
            end)
          end)
          |> String.replace(~r/\s+(DIFFERENCE|TIME|CHANGE)\s+""/, "")
          |> String.replace(~r/\s{2,}/, " ")
          |> String.trim()

        warns = for {_, %{"warn" => w}} <- props, w != nil, do: {:warn, w}
        {[{:ok, "#{line}   ; #{s0}"} | warns], ctx}
    end
  end

  defp modality(s) do
    cond do
      Regex.match?(~r/\b(never|must not|mustn'?t|do not|don'?t|forbid|forbidden)\b/i, s) ->
        "forbidden"

      Regex.match?(~r/\b(may|can|allowed|permit|permitted|is free to)\b/i, s) ->
        "permitted"

      Regex.match?(~r/\b(always|invariably|at all times|must always)\b/i, s) ->
        "necessary"

      true ->
        "obligatory"
    end
  end

  # ponytail: the prototype's heuristics verbatim — booleans from presence words, enums by name, "VERB on|off THING"
  defp slot_props(text, act?, ctx) do
    c = text |> String.downcase() |> String.replace(~r/^the\s+/, "")
    thing = Things.find(ctx.things, c) || ctx.last_thing
    ctx = if thing && not act?, do: %{ctx | last_thing: thing}, else: ctx
    props = %{"" => String.trim(text), "thing" => (thing && thing.name) || c}

    kv =
      thing &&
        Enum.find_value(thing.fields, fn {f, sc} ->
          cond do
            sc["type"] == "boolean" ->
              neg =
                Regex.match?(
                  ~r/\b(no ?one|nobody|none|nothing|empty|vacant|not |isn'?t|leaves|left|gone|absent|false)\b/,
                  c
                )

              pos =
                Regex.match?(
                  ~r/\b(#{f}|someone|somebody|anyone|present|occupied|detected|there|arrives|enters|true)\b/,
                  c
                )

              strong_pos =
                Regex.match?(
                  ~r/\b(#{f}|someone|somebody|anyone|present|occupied|detected|arrives|enters|true)\b/,
                  c
                )

              if neg or pos, do: {"#{f}=#{if neg, do: "false", else: "true"}", neg and strong_pos}

            is_list(sc["enum"]) ->
              Enum.find_value(sc["enum"], fn e ->
                if Regex.match?(~r/\b#{e}\b/, c), do: {"#{f}=#{e}", false}
              end)

            true ->
              nil
          end
        end)

    {kv, ambiguous} =
      case kv do
        {kv, amb} -> {kv, amb}
        nil -> {nil, false}
      end

    props =
      props
      |> Map.put("kv", kv || "?=" <> c)
      |> Map.put(
        "warn",
        if(ambiguous,
          do: "\"#{String.trim(text)}\" names both presence and absence; heard as #{kv}",
          else: nil
        )
      )

    dur =
      case Things.duration(c) do
        {:ok, _} ->
          [_, n, u] = Regex.run(~r/^(\d+|[a-z]+)\s*(\w+)$/, c)
          "#{number(n)} #{u}"

        :error ->
          String.trim(text)
      end

    props = Map.put(props, "dur", dur)

    {a_thing, civ, to, from} =
      case Regex.run(
             ~r/^(\w+)\s+(on|off)?\s*(?:the\s+)?(.+?)(?:\s+(?:to\s+)?(on|off|[a-z]+))?$/,
             c
           ) do
        [_, verb, on_off, rest | tail] ->
          a = Things.find(ctx.things, rest)
          to = first_nonempty([on_off | tail])
          civ = Civ.for_verb(ctx.civ, verb) || Civ.get(ctx.civ, "OBJECT.EDIT")
          {field, sc} = (a && Enum.at(a.set, 0)) || {nil, nil}
          to_v = (sc && Enum.find(sc["enum"] || [], &(&1 == to))) || to
          from = (a && field && Things.other(a, field, to_v)) || ""
          {a, civ, to_v, from}

        nil ->
          {nil, Civ.get(ctx.civ, "OBJECT.EDIT"), "", ""}
      end

    props =
      props
      |> Map.put("civ", (civ && civ.id) || "OBJECT.EDIT")
      |> Map.put("to", if(to in [nil, ""], do: "?", else: to))
      |> Map.put("from", from)

    props =
      if act?,
        do: Map.put(props, "thing", (a_thing && a_thing.name) || props["thing"]),
        else: props

    {props, ctx}
  end

  defp first_nonempty(xs), do: Enum.find(xs, "", &(&1 not in [nil, ""]))

  @numbers %{
    "one" => "1",
    "two" => "2",
    "three" => "3",
    "four" => "4",
    "five" => "5",
    "six" => "6",
    "seven" => "7",
    "eight" => "8",
    "nine" => "9",
    "ten" => "10",
    "fifteen" => "15",
    "twenty" => "20",
    "thirty" => "30",
    "sixty" => "60"
  }
  defp number(n), do: Map.get(@numbers, n, n)
end
