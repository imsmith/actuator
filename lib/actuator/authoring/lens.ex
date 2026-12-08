defmodule Actuator.Authoring.Lens do
  @moduledoc """
  Transclusion. The rule is a projection of the policies through the code
  template; an edit to it is routed by the segments it touched: a value
  segment is information and goes back to the vocabulary line it came from,
  a literal segment is frame and goes back to the template. Spans whose
  value is itself derived (the reference, the symbol, the uuid, the
  statement, the event, the module, the revert block) are never information.
  """

  alias Actuator.Authoring.Mustache
  alias Actuator.Authoring.Vocabulary.Grammar

  @derived ~r/^policies\.\d+\.(ref|sym|uuid|statement|EV)$|^EV$|^MOD$|^revs\./

  @type edit ::
          {:info, String.t(), String.t()}
          | {:frame, {non_neg_integer, non_neg_integer}, String.t()}
          | :derived
          | :both

  @doc "Routes the change from `old` (the projection) to `new` (the buffer)."
  @spec edit(String.t(), String.t(), [Mustache.segment()]) :: edit
  def edit(old, new, _segs) when old == new, do: :derived

  def edit(old, new, segs) do
    p = common_prefix(old, new)
    q = common_suffix(old, new, p)
    {a, b} = {p, byte_size(old) - q}
    repl = binary_part(new, p, byte_size(new) - q - p)
    delta = byte_size(new) - byte_size(old)

    touched =
      Enum.filter(segs, fn sg ->
        (sg.e > a and sg.s < b) or (a == b and a >= sg.s and a <= sg.e)
      end)

    {vals, lits} = Enum.split_with(touched, &(&1.kind == :val))

    {vals, lits} =
      if a == b and vals != [] and lits != [] do
        if Regex.match?(~r/^[\w-]/, repl) and Enum.any?(vals, &(&1.e == a and not derived?(&1))),
          do: {vals, []},
          else: {[], lits}
      else
        {vals, lits}
      end

    cond do
      touched == [] ->
        :derived

      vals != [] and lits == [] and Enum.all?(vals, &(&1.path == hd(vals).path)) ->
        v = hd(vals)

        if derived?(v),
          do: :derived,
          else: {:info, v.path, binary_part(new, v.s, v.e - v.s + delta)}

      vals != [] ->
        :both

      true ->
        first = hd(lits)
        last = List.last(lits)
        t0 = first.t0 + max(0, a - first.s)
        t1 = last.t0 + min(last.e - last.s, b - last.s)
        {:frame, {t0, t1}, binary_part(new, a, byte_size(new) - q - a)}
    end
  end

  @doc "Rewrites the template range."
  @spec apply_frame(String.t(), {non_neg_integer, non_neg_integer}, String.t()) :: String.t()
  def apply_frame(template, {t0, t1}, text) do
    binary_part(template, 0, t0) <> text <> binary_part(template, t1, byte_size(template) - t1)
  end

  @doc """
  Lands an information edit in the vocabulary line the value came from.
  `policies.<i>.acts.<j>.(thing|to|from|civ)`, `policies.<i>.trig.(thing|kv|field|value|lit|time|dur)`.
  """
  @spec apply_info([String.t()], [map], Grammar.t(), String.t(), String.t()) ::
          {:ok, [String.t()]} | :error
  def apply_info(lines, policies, grammar, path, value) do
    with [_, i, key] <- Regex.run(~r/^policies\.(\d+)\.(.*)$/, path),
         %{"line" => ln} <- Enum.at(policies, String.to_integer(i)),
         line when is_binary(line) <- Enum.at(lines, ln - 1),
         {:ok, tree} <- Grammar.parse_line(grammar, line),
         {:ok, new_code} <- rewrite(tree, line, key, unquote_value(value)) do
      {:ok, List.replace_at(lines, ln - 1, new_code)}
    else
      _ -> :error
    end
  end

  @doc """
  The information spans, `{start, end}`, for the buffer to mark. Segments
  are byte offsets; with the rendered `text` the spans are returned in
  characters, which is what the buffer counts in.
  """
  @spec marks([Mustache.segment()], String.t() | nil) :: [{non_neg_integer, non_neg_integer}]
  def marks(segs, text \\ nil) do
    spans = for %{kind: :val, s: s, e: e} = sg <- segs, e > s, not derived?(sg), do: {s, e}

    case text do
      nil -> spans
      text -> Enum.map(spans, fn {s, e} -> {chars(text, s), chars(text, e)} end)
    end
  end

  # ponytail: O(n) per span; a running byte→char table if rules get long
  defp chars(text, byte),
    do: text |> binary_part(0, min(byte, byte_size(text))) |> String.length()

  defp derived?(%{path: nil}), do: true
  defp derived?(%{path: path}), do: Regex.match?(@derived, path)

  defp unquote_value(v), do: v |> String.trim() |> String.replace(~r/^"|"$/, "")

  defp rewrite(tree, line, key, val) do
    trig = Grammar.find(tree, "trigger")

    kv_node =
      trig &&
        Grammar.find(Grammar.find(trig, "held") || Grammar.find(trig, "change") || trig, "kv")

    target =
      case key do
        "trig.thing" ->
          {Grammar.find(trig, "thing"), val}

        "trig.kv" ->
          {kv_node, val}

        k when k in ["trig.field", "trig.value", "trig.lit"] ->
          [f, v] = kv_node |> Grammar.value() |> String.split("=", parts: 2)
          {kv_node, if(k == "trig.field", do: "#{val}=#{v}", else: "#{f}=#{val}")}

        k when k in ["trig.time", "trig.dur"] ->
          {Grammar.find(trig, "time"), spoken_duration(val)}

        _ ->
          case Regex.run(~r/^acts\.(\d+)\.(thing|to|from|civ)$/, key) do
            [_, j, what] ->
              act = Enum.at(Grammar.all(tree, "action"), String.to_integer(j))
              {act && Grammar.find(act, what), val}

            nil ->
              {nil, val}
          end
      end

    case target do
      {nil, _} ->
        :error

      {node, v} ->
        leaf = node |> Grammar.leaves() |> Enum.find(&(&1.class in [:string, :civ]))
        text = if leaf.class == :string, do: "\"#{v}\"", else: v

        {:ok,
         binary_part(line, 0, leaf.s) <>
           text <> binary_part(line, leaf.e, byte_size(line) - leaf.e)}
    end
  end

  defp spoken_duration(val) do
    case Regex.run(~r/^(\d+)(ms|s|min|h|d)$/, val) do
      [_, n, u] ->
        "#{n} #{%{"ms" => "ms", "s" => "seconds", "min" => "minutes", "h" => "hours", "d" => "days"}[u]}"

      nil ->
        val
    end
  end

  defp common_prefix(a, b), do: common_prefix(a, b, 0)

  defp common_prefix(<<c, ra::binary>>, <<c, rb::binary>>, n), do: common_prefix(ra, rb, n + 1)
  defp common_prefix(_, _, n), do: n

  defp common_suffix(a, b, p) do
    max = min(byte_size(a), byte_size(b)) - p

    Enum.reduce_while(1..max//1, 0, fn i, _ ->
      if binary_part(a, byte_size(a) - i, 1) == binary_part(b, byte_size(b) - i, 1),
        do: {:cont, i},
        else: {:halt, i - 1}
    end)
  end
end
