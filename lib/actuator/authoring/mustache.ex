defmodule Actuator.Authoring.Mustache do
  @moduledoc """
  The small mustache the authoring templates use, with provenance: every
  output segment is either a literal copied from a template range or a value
  looked up by a dotted path. The lens needs the segments to tell an
  information edit from a frame edit.

  Tags: `{{k}}`, `{{a.b}}`, `{{.}}`, `{{#s}}…{{/s}}` (a list iterates, a map
  pushes a frame, another truthy value renders once), `{{^s}}…{{/s}}`.
  `{{xs.length}}` is the list's length. A section tag alone on its line
  takes the line with it. Lookup walks the context stack outward.
  """

  @type segment :: %{
          s: non_neg_integer,
          e: non_neg_integer,
          kind: :lit | :val,
          path: String.t() | nil,
          t0: non_neg_integer,
          t1: non_neg_integer
        }

  @tag ~r/\{\{([#^\/]?)\s*([^{}]*?)\s*\}\}/

  @doc "Renders `template` against `data` (string keys)."
  @spec render(String.t(), map) :: String.t()
  def render(template, data), do: template |> render_segments(data) |> elem(0)

  @doc "Renders and returns the output with its segments, in output order."
  @spec render_segments(String.t(), map) :: {String.t(), [segment]}
  def render_segments(template, data) do
    {out, segs} = walk(template, [data], [""], 0, [], [])
    out = IO.iodata_to_binary(out)
    {out, Enum.reverse(segs)}
  end

  # Returns {iodata_reversed, segs_reversed}; positions are byte offsets of the output so far (`pos`).
  defp walk(src, stack, names, base, out, segs) do
    {out, segs, _pos} = do_walk(src, stack, names, base, out, segs, out_len(out))
    {Enum.reverse(out), segs}
  end

  defp out_len(out), do: out |> Enum.reverse() |> IO.iodata_length()

  defp do_walk(src, stack, names, base, out, segs, pos) do
    case Regex.run(@tag, src, return: :index) do
      nil ->
        lit(src, 0, byte_size(src), base, out, segs, pos)

      [{a, len}, {ka, kl}, {na, nl}] ->
        kind = binary_part(src, ka, kl)
        key = binary_part(src, na, nl)
        b = a + len

        {la, lb} =
          if kind != "" and standalone(src, a, b), do: standalone_range(src, a, b), else: {a, b}

        {out, segs, pos} = lit(src, 0, la, base, out, segs, pos)
        rest = binary_part(src, lb, byte_size(src) - lb)

        case kind do
          "" ->
            {v, frame} = lookup(stack, key)
            text = to_text(v)
            path = path_of(names, frame, key)

            seg = %{
              s: pos,
              e: pos + byte_size(text),
              kind: :val,
              path: path,
              t0: base + a,
              t1: base + b
            }

            do_walk(
              rest,
              stack,
              names,
              base + lb,
              [text | out],
              [seg | segs],
              pos + byte_size(text)
            )

          "/" ->
            do_walk(rest, stack, names, base + lb, out, segs, pos)

          _ ->
            case close(rest, 0, 0) do
              nil ->
                text = "⟪unclosed {{#{kind}#{key}}}⟫"
                {[text | out], segs, pos + byte_size(text)}

              {ca, cb} ->
                {ia, ib} =
                  if standalone(rest, ca, cb), do: standalone_range(rest, ca, cb), else: {ca, cb}

                inner = binary_part(rest, 0, ia)
                after_close = binary_part(rest, ib, byte_size(rest) - ib)
                {v, frame} = lookup(stack, key)
                nm = path_of(names, frame, key)

                {out, segs, pos} =
                  section(kind, v, inner, stack, names, nm, base + lb, out, segs, pos)

                do_walk(after_close, stack, names, base + lb + ib, out, segs, pos)
            end
        end
    end
  end

  defp section("#", v, inner, stack, names, nm, base, out, segs, pos) when is_list(v) do
    v
    |> Enum.with_index()
    |> Enum.reduce({out, segs, pos}, fn {item, i}, {o, s, p} ->
      do_walk(inner, [item | stack], ["#{nm}.#{i}" | names], base, o, s, p)
    end)
  end

  defp section("#", v, inner, stack, names, nm, base, out, segs, pos) when is_map(v),
    do: do_walk(inner, [v | stack], [nm | names], base, out, segs, pos)

  defp section("#", v, inner, stack, names, _nm, base, out, segs, pos) do
    if truthy?(v), do: do_walk(inner, stack, names, base, out, segs, pos), else: {out, segs, pos}
  end

  defp section("^", v, inner, stack, names, _nm, base, out, segs, pos) do
    if truthy?(v), do: {out, segs, pos}, else: do_walk(inner, stack, names, base, out, segs, pos)
  end

  defp lit(_src, a, b, _base, out, segs, pos) when b <= a, do: {out, segs, pos}

  defp lit(src, a, b, base, out, segs, pos) do
    text = binary_part(src, a, b - a)
    seg = %{s: pos, e: pos + byte_size(text), kind: :lit, path: nil, t0: base + a, t1: base + b}
    {[text | out], [seg | segs], pos + byte_size(text)}
  end

  # The matching close tag's {start, end} in `src`, skipping nested sections.
  defp close(src, from, depth) do
    rest = binary_part(src, from, byte_size(src) - from)

    case Regex.run(@tag, rest, return: :index) do
      nil ->
        nil

      [{a, len}, {ka, kl}, _] ->
        kind = binary_part(rest, ka, kl)
        a = from + a
        b = a + len

        cond do
          kind in ["#", "^"] -> close(src, b, depth + 1)
          kind == "/" and depth == 0 -> {a, b}
          kind == "/" -> close(src, b, depth - 1)
          true -> close(src, b, depth)
        end
    end
  end

  defp standalone(src, a, b) do
    before = binary_part(src, 0, a)
    after_tag = binary_part(src, b, byte_size(src) - b)
    Regex.match?(~r/(^|\n)[ \t]*$/, before) and Regex.match?(~r/^[ \t]*(\n|$)/, after_tag)
  end

  defp standalone_range(src, a, b) do
    before = binary_part(src, 0, a)
    la = a - byte_size(List.last(Regex.run(~r/[ \t]*$/, before)) || "")
    after_tag = binary_part(src, b, byte_size(src) - b)
    lb = b + byte_size(hd(Regex.run(~r/^[ \t]*\n?/, after_tag)))
    {la, lb}
  end

  defp lookup(stack, "."), do: {hd(stack), 0}

  defp lookup(stack, key) do
    parts = String.split(key, ".")

    stack
    |> Enum.with_index()
    |> Enum.find_value({nil, -1}, fn {ctx, i} ->
      case get(ctx, parts) do
        {:ok, v} -> {v, i}
        :miss -> nil
      end
    end)
  end

  defp get(v, []), do: {:ok, v}
  defp get(v, ["length"]) when is_list(v), do: {:ok, length(v)}
  defp get(%{} = m, [k | rest]) when is_map_key(m, k), do: get(m[k], rest)
  defp get(_, _), do: :miss

  # names is a stack parallel to `stack` (head = innermost); frame is the index found.
  defp path_of(names, frame, key) do
    prefix = if frame >= 0, do: Enum.at(names, frame), else: ""

    case {prefix, key} do
      {"", "."} -> "."
      {p, "."} -> p
      {"", k} -> k
      {p, k} -> "#{p}.#{k}"
    end
  end

  defp truthy?(nil), do: false
  defp truthy?(false), do: false
  defp truthy?(""), do: false
  defp truthy?(0), do: false
  defp truthy?([]), do: false
  defp truthy?(_), do: true

  defp to_text(nil), do: ""
  defp to_text(v) when is_binary(v), do: v
  defp to_text(v), do: to_string(v)
end
