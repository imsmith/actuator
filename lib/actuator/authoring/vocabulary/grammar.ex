defmodule Actuator.Authoring.Vocabulary.Grammar do
  @moduledoc """
  The vocabulary grammar: an ISO 14977 EBNF subset (`=`, `,`, `|`, `[ ]`,
  `{ }`, `( )`, `"terminal"`, `(* comment *)`, `;`) and a backtracking
  matcher over a vocabulary line's tokens. A rule named after a token class
  (`string`, `civ`, `facets`, `word`) matches one token of that class. The
  policy stage reads the node names `trigger thing kv time action civ from
  to facets`, so those rules must exist.
  """

  @classes ~w(string civ facets word)
  @required ~w(statement trigger thing action)

  @type expr ::
          {:term, String.t()}
          | {:ref, String.t()}
          | {:seq, [expr]}
          | {:alt, [expr]}
          | {:opt, expr}
          | {:rep, expr}
  @type t :: %{rules: %{String.t() => expr}, start: String.t(), order: [String.t()]}

  @type token :: %{
          class: :string | :civ | :facets | :word,
          v: String.t() | %{String.t() => String.t()},
          s: non_neg_integer,
          e: non_neg_integer
        }
  @type tree :: %{node: String.t(), children: [tree] | nil, tok: token | nil}

  @doc "Parses EBNF text. The error carries the line."
  @spec parse(String.t()) :: {:ok, t} | {:error, {pos_integer, String.t()}}
  def parse(text) do
    src = Regex.replace(~r/\(\*.*?\*\)/s, text, fn m -> Regex.replace(~r/[^\n]/, m, " ") end)
    toks = lex(src)

    with {:ok, rules, order} <- rules(toks, %{}, []),
         :ok <- check(rules) do
      {:ok, %{rules: rules, start: List.first(order) || "statement", order: order}}
    end
  end

  @doc "Every terminal, in order of first appearance."
  @spec keywords(t) :: [String.t()]
  def keywords(%{rules: rules, order: order}) do
    order |> Enum.flat_map(&terms(rules[&1])) |> Enum.uniq()
  end

  @doc "Rewrites the terminal `from` as `to` in the EBNF text."
  @spec rename_terminal(String.t(), String.t(), String.t()) :: String.t()
  def rename_terminal(text, from, to), do: String.replace(text, "\"#{from}\"", "\"#{to}\"")

  @doc """
  Parses one vocabulary line (a `;` outside quotes starts a comment). The
  error is `{column, "expected X or Y, got Z"}`.
  """
  @spec parse_line(t, String.t()) :: {:ok, tree} | {:error, {non_neg_integer, String.t()}}
  def parse_line(%{start: start} = g, line) do
    code = code_part(line)

    with {:ok, toks} <- tokens(code) do
      far = :ets.new(:far, [:set])
      :ets.insert(far, {:i, -1, []})

      results =
        match(g, {:ref, start}, toks, 0, far)
        |> Enum.filter(fn {i, _} -> i == length(toks) end)

      [{:i, fi, exp}] = :ets.lookup(far, :i)
      :ets.delete(far)

      case results do
        [{_, [%{node: ^start} = tree]} | _] ->
          {:ok, tree}

        [] ->
          {col, seen} =
            case Enum.at(toks, fi) do
              nil -> {byte_size(String.trim_trailing(code)), "end of line"}
              t -> {t.s, binary_part(code, t.s, t.e - t.s)}
            end

          exp = exp |> Enum.reverse() |> Enum.uniq() |> Enum.join(" or ")
          {:error, {col, "expected #{exp}, got #{seen}"}}
      end
    end
  end

  @doc "The first node named `name` under `tree`, depth first."
  @spec find(tree | nil, String.t()) :: tree | nil
  def find(nil, _), do: nil

  def find(%{children: children}, name) when is_list(children) do
    Enum.find_value(children, fn c ->
      if c.node == name, do: c, else: find(c, name)
    end)
  end

  def find(_, _), do: nil

  @doc "Every node named `name` under `tree`, in order, not descending into a match."
  @spec all(tree, String.t()) :: [tree]
  def all(%{children: children}, name) when is_list(children) do
    Enum.flat_map(children, fn c -> if c.node == name, do: [c], else: all(c, name) end)
  end

  def all(_, _), do: []

  @doc "The leaf tokens under a node, in order."
  @spec leaves(tree) :: [token]
  def leaves(%{tok: tok}) when tok != nil, do: [tok]
  def leaves(%{children: cs}) when is_list(cs), do: Enum.flat_map(cs, &leaves/1)
  def leaves(_), do: []

  @doc "The node's span in the line, `{start, end}` in bytes."
  @spec span(tree) :: {non_neg_integer, non_neg_integer}
  def span(tree) do
    ls = leaves(tree)
    {hd(ls).s, List.last(ls).e}
  end

  @doc "The node's source text."
  @spec text(tree) :: String.t()
  def text(tree), do: tree |> leaves() |> Enum.map_join(" ", & &1.text)

  @doc "A string leaf unquoted, a civ or word as written, a facets map; of a nonterminal, its first string or civ leaf."
  @spec value(tree | nil) :: String.t() | map | nil
  def value(nil), do: nil
  def value(%{tok: %{v: v}}), do: v

  def value(tree) do
    case Enum.find(leaves(tree), &(&1.class in [:string, :civ])) do
      nil -> nil
      t -> t.v
    end
  end

  @doc "The facets of the line, `%{}` when none."
  @spec facets(tree) :: %{String.t() => String.t()}
  def facets(tree) do
    case find(tree, "facets") do
      nil -> %{}
      f -> value(f)
    end
  end

  # ── EBNF ──────────────────────────────────────────────────────────────

  defp lex(src) do
    Regex.scan(~r/"([^"]*)"|'([^']*)'|([A-Za-z_][\w-]*)|([=,|;\[\]{}()])|(\S)/, src,
      return: :index
    )
    |> Enum.map(fn [{a, len} | groups] ->
      line = src |> binary_part(0, a) |> String.split("\n") |> length()
      word = binary_part(src, a, len)

      case groups do
        [{s, l} | _] when s >= 0 -> {:lit, binary_part(src, s, l), line}
        [_, {s, l} | _] when s >= 0 -> {:lit, binary_part(src, s, l), line}
        [_, _, {s, _} | _] when s >= 0 -> {:id, word, line}
        [_, _, _, {s, _} | _] when s >= 0 -> {:sym, word, line}
        _ -> {:bad, word, line}
      end
    end)
  end

  defp rules([], rules, order), do: {:ok, rules, Enum.reverse(order)}

  defp rules([{:id, name, line}, {:sym, "=", _} | rest], rules, order) do
    with {:ok, expr, rest} <- alt(rest, line) do
      case rest do
        [{:sym, ";", _} | rest] -> rules(rest, Map.put(rules, name, expr), [name | order])
        _ -> {:error, {line, "#{name}: missing ;"}}
      end
    end
  end

  defp rules([{_, w, line} | _], _, _),
    do: {:error, {line, "expected a rule name = … ;, got #{w}"}}

  defp alt(toks, line) do
    with {:ok, first, rest} <- seq(toks, line) do
      collect(rest, line, [first], :alt, "|", &seq/2)
    end
  end

  defp seq(toks, line) do
    with {:ok, first, rest} <- factor(toks, line) do
      collect(rest, line, [first], :seq, ",", &factor/2)
    end
  end

  defp collect([{:sym, sep, _} | rest], line, acc, kind, sep, next) do
    with {:ok, x, rest} <- next.(rest, line), do: collect(rest, line, [x | acc], kind, sep, next)
  end

  defp collect(rest, _line, [one], _kind, _sep, _next), do: {:ok, one, rest}
  defp collect(rest, _line, acc, kind, _sep, _next), do: {:ok, {kind, Enum.reverse(acc)}, rest}

  defp factor([{:lit, v, _} | rest], _), do: {:ok, {:term, v}, rest}
  defp factor([{:id, v, _} | rest], _), do: {:ok, {:ref, v}, rest}

  defp factor([{:sym, open, line} | rest], _) when open in ["[", "{", "("] do
    close = %{"[" => "]", "{" => "}", "(" => ")"}[open]

    with {:ok, e, rest} <- alt(rest, line) do
      case rest do
        [{:sym, ^close, _} | rest] ->
          {:ok, (open == "[" && {:opt, e}) || (open == "{" && {:rep, e}) || e, rest}

        _ ->
          {:error, {line, "missing #{close}"}}
      end
    end
  end

  defp factor([{_, w, line} | _], _), do: {:error, {line, "unexpected #{w}"}}
  defp factor([], line), do: {:error, {line, "expected a terminal, a rule name, [ { or ("}}

  defp check(rules) do
    refs = rules |> Map.values() |> Enum.flat_map(&refs/1) |> Enum.uniq()

    cond do
      (missing = Enum.find(refs, &(not Map.has_key?(rules, &1) and &1 not in @classes))) != nil ->
        {:error, {0, "#{missing}: no such rule (classes: #{Enum.join(@classes, " ")})"}}

      (need = Enum.find(@required, &(not Map.has_key?(rules, &1)))) != nil ->
        {:error, {0, "the policy stage needs a rule named #{need}"}}

      true ->
        :ok
    end
  end

  defp refs({:ref, r}), do: [r]
  defp refs({:term, _}), do: []
  defp refs({k, xs}) when k in [:seq, :alt], do: Enum.flat_map(xs, &refs/1)
  defp refs({_, x}), do: refs(x)

  defp terms({:term, t}), do: [t]
  defp terms({:ref, _}), do: []
  defp terms({k, xs}) when k in [:seq, :alt], do: Enum.flat_map(xs, &terms/1)
  defp terms({_, x}), do: terms(x)

  # ── line tokens ───────────────────────────────────────────────────────

  @doc false
  @spec code_part(String.t()) :: String.t()
  def code_part(line) do
    case Regex.run(~r/^(?:[^";]|"[^"]*")*?(?=;)/, line) do
      [code] -> code
      nil -> line
    end
  end

  @doc false
  @spec tokens(String.t()) :: {:ok, [token]} | {:error, {non_neg_integer, String.t()}}
  def tokens(code) do
    Regex.scan(~r/"([^"]*)"|"([^"]*)$|\[([^\]]*)\]|(\[)|(\S+)/, code, return: :index)
    |> Enum.reduce_while({:ok, []}, fn [{a, len} | groups], {:ok, acc} ->
      text = binary_part(code, a, len)
      base = %{s: a, e: a + len, text: text}

      case groups do
        [{s, l} | _] when s >= 0 ->
          {:cont, {:ok, [Map.merge(base, %{class: :string, v: binary_part(code, s, l)}) | acc]}}

        [_, {s, _} | _] when s >= 0 ->
          {:halt,
           {:error,
            {a, "unterminated \" after #{binary_part(code, s, min(8, byte_size(code) - s))}"}}}

        [_, _, {s, l} | _] when s >= 0 ->
          pairs =
            code
            |> binary_part(s, l)
            |> String.split(~r/[\s,]+/, trim: true)
            |> Enum.map(fn kv ->
              case String.split(kv, "=", parts: 2) do
                [k, v] -> {k, v}
                [k] -> {k, ""}
              end
            end)
            |> Map.new()

          {:cont, {:ok, [Map.merge(base, %{class: :facets, v: pairs}) | acc]}}

        [_, _, _, {s, _} | _] when s >= 0 ->
          {:halt, {:error, {a, "unclosed [facets]"}}}

        _ ->
          class = if Regex.match?(~r/^[A-Z]+(\.[A-Z_]+)+$/, text), do: :civ, else: :word
          v = if class == :word, do: String.upcase(text), else: text
          {:cont, {:ok, [Map.merge(base, %{class: class, v: v}) | acc]}}
      end
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      err -> err
    end
  end

  # ── matcher: every way `expr` can match from token `i`; `far` records the furthest failure ──

  defp match(_g, {:term, t}, toks, i, far) do
    up = String.upcase(t)

    case Enum.at(toks, i) do
      %{class: :word, v: ^up} = tok ->
        [{i + 1, [%{node: t, children: nil, tok: tok}]}]

      _ ->
        note(far, i, t)
        []
    end
  end

  defp match(g, {:ref, name}, toks, i, far) when name in @classes do
    cls = String.to_existing_atom(name)

    case Enum.at(toks, i) do
      %{class: ^cls} = tok ->
        [{i + 1, [%{node: name, children: nil, tok: tok}]}]

      _ ->
        note(far, i, name)
        _ = g
        []
    end
  end

  defp match(g, {:ref, name}, toks, i, far) do
    case g.rules[name] do
      nil ->
        []

      expr ->
        for {j, nodes} <- match(g, expr, toks, i, far),
            do: {j, [%{node: name, children: nodes, tok: nil}]}
    end
  end

  defp match(g, {:seq, xs}, toks, i, far) do
    Enum.reduce_while(xs, [{i, []}], fn x, cur ->
      next =
        for {j, nodes} <- cur, {k, more} <- match(g, x, toks, j, far), do: {k, nodes ++ more}

      if next == [], do: {:halt, []}, else: {:cont, next}
    end)
  end

  defp match(g, {:alt, xs}, toks, i, far), do: Enum.flat_map(xs, &match(g, &1, toks, i, far))

  defp match(g, {:opt, x}, toks, i, far), do: [{i, []} | match(g, x, toks, i, far)]

  defp match(g, {:rep, x}, toks, i, far), do: rep(g, x, toks, [{i, []}], far, [{i, []}], 40)

  defp rep(_g, _x, _toks, _frontier, _far, out, 0), do: out

  defp rep(g, x, toks, frontier, far, out, n) do
    next =
      for {j, nodes} <- frontier,
          {k, more} <- match(g, x, toks, j, far),
          k > j,
          do: {k, nodes ++ more}

    if next == [], do: out, else: rep(g, x, toks, next, far, out ++ next, n - 1)
  end

  defp note(far, i, what) do
    [{:i, fi, exp}] = :ets.lookup(far, :i)

    cond do
      i > fi -> :ets.insert(far, {:i, i, [what]})
      i == fi -> :ets.insert(far, {:i, i, [what | exp]})
      true -> :ok
    end
  end
end
