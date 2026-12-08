defmodule Actuator.Authoring.Record do
  @moduledoc """
  `author.tcl`: everything the author put in and nothing derived. One Tcl
  command per line:

      name NAME                 the package
      target SPEC               the outbound target, a catalog spec
      import MODULE             a YANG module from the catalog terms
      namespace MODULE NS       an Anemos namespace the author set
      inbound PATH              the listener path
      field NAME TYPE           a trigger leaf declared at the prompt
      transition {TEXT}         a transition added at the action prompt
      said {TEXT}               an utterance
      heard -|{LINE}            the vocabulary line as pinned, `-` to re-derive
      rule {TEXT}               a starting rule, for a record with nothing said
      reading|grammar|policy|code {TEXT}   a transform edited away from its default

  Decoding never raises: an unknown command or an unterminated brace is a
  diagnostic and everything before it loads.
  """

  alias Actuator.Authoring.Defaults

  defstruct name: nil,
            said: [],
            heard: [],
            imports: [],
            target: nil,
            namespaces: %{},
            inbound: nil,
            fields: [],
            transitions: [],
            rule: nil,
            reading: nil,
            grammar: nil,
            policy: nil,
            code: nil

  @type t :: %__MODULE__{
          name: String.t() | nil,
          said: [String.t()],
          heard: [String.t() | nil],
          imports: [String.t()],
          target: String.t() | nil,
          namespaces: %{String.t() => String.t()},
          inbound: String.t() | nil,
          fields: [{String.t(), String.t()}],
          transitions: [String.t()],
          rule: String.t() | nil,
          reading: String.t() | nil,
          grammar: String.t() | nil,
          policy: String.t() | nil,
          code: String.t() | nil
        }

  @transforms ~w(reading grammar policy code)a

  @doc "Reads a record. Diagnostics are `author.tcl line N: …`."
  @spec decode(String.t()) :: {:ok, t, [String.t()]}
  def decode(text) do
    {commands, diags} =
      case ExCpn.Tcl.commands(text) do
        {:ok, cmds} ->
          {cmds, []}

        {:error, {line, msg}} ->
          before = text |> String.split("\n") |> Enum.take(max(line - 1, 0)) |> Enum.join("\n")
          {:ok, cmds} = ExCpn.Tcl.commands(before)
          {cmds, ["author.tcl line #{line}: #{msg}"]}
      end

    {record, diags} = Enum.reduce(commands, {%__MODULE__{}, diags}, &command/2)

    {:ok, %{record | heard: pad(record.heard, length(record.said))},
     Enum.reverse(diags) |> Enum.sort()}
  end

  defp command(%{words: words, line: n}, {r, diags}) do
    case words do
      ["name", v] ->
        {%{r | name: v}, diags}

      ["target", v] ->
        {%{r | target: v}, diags}

      ["import", v] ->
        {%{r | imports: r.imports ++ [v]}, diags}

      ["namespace", m, ns] ->
        {%{r | namespaces: Map.put(r.namespaces, m, ns)}, diags}

      ["inbound", v] ->
        {%{r | inbound: v}, diags}

      ["field", name, type] ->
        {%{r | fields: r.fields ++ [{name, type}]}, diags}

      ["transition", v] ->
        {%{r | transitions: r.transitions ++ [v]}, diags}

      ["said", v] ->
        {%{r | said: r.said ++ [v]}, diags}

      ["heard", "-"] ->
        {%{r | heard: pad(r.heard, length(r.said) - 1) ++ [nil]}, diags}

      ["heard", v] ->
        {%{r | heard: pad(r.heard, length(r.said) - 1) ++ [v]}, diags}

      ["rule", v] ->
        {%{r | rule: v}, diags}

      [k, v] when k in ~w(reading grammar policy code) ->
        {Map.put(r, String.to_existing_atom(k), v), diags}

      [k | _] ->
        {r, ["author.tcl line #{n}: unknown command #{k}" | diags]}

      [] ->
        {r, diags}
    end
  end

  defp pad(list, n) when length(list) >= n, do: list
  defp pad(list, n), do: list ++ List.duplicate(nil, n - length(list))

  @doc "Writes a record. Transforms equal to their defaults are left out."
  @spec encode(t) :: String.t()
  def encode(%__MODULE__{} = r) do
    heard = pad(r.heard, length(r.said))

    [
      r.name && "name #{word(r.name)}",
      r.target && "target #{word(r.target)}",
      Enum.map(r.imports, &"import #{word(&1)}"),
      Enum.map(Enum.sort(r.namespaces), fn {m, ns} -> "namespace #{word(m)} #{word(ns)}" end),
      r.inbound && "inbound #{word(r.inbound)}",
      Enum.map(r.fields, fn {n, t} -> "field #{word(n)} #{word(t)}" end),
      Enum.map(r.transitions, &"transition #{word(&1)}"),
      Enum.zip(r.said, heard)
      |> Enum.map(fn {s, h} -> "said #{word(s)}\nheard #{if h, do: word(h), else: "-"}" end),
      r.rule && "rule #{word(r.rule)}",
      Enum.map(@transforms, fn k ->
        v = Map.get(r, k)
        if v != nil and v != apply(Defaults, k, []), do: "#{k} #{word(v)}"
      end)
    ]
    |> List.flatten()
    |> Enum.filter(& &1)
    |> Enum.map_join("", &(&1 <> "\n"))
  end

  @doc "The four transforms, defaults filled in."
  @spec transforms(t) :: %{
          reading: String.t(),
          grammar: String.t(),
          policy: String.t(),
          code: String.t()
        }
  def transforms(%__MODULE__{} = r) do
    Map.new(@transforms, fn k -> {k, Map.get(r, k) || apply(Defaults, k, [])} end)
  end

  # A word is braced when it has anything Tcl would split on and its braces
  # balance; otherwise it is quoted with backslash escapes, so unbalanced
  # braces and trailing backslashes survive the round trip.
  defp word(s) do
    cond do
      s != "" and not String.match?(s, ~r/[\s{}"\;#$\[\]\\]/) -> s
      balanced?(s) and not String.contains?(s, "\\") -> "{" <> s <> "}"
      true -> "\"" <> String.replace(s, ["\\", "\""], &("\\" <> &1)) <> "\""
    end
  end

  defp balanced?(s) do
    s
    |> String.graphemes()
    |> Enum.reduce_while(0, fn
      "{", d -> {:cont, d + 1}
      "}", 0 -> {:halt, -1}
      "}", d -> {:cont, d - 1}
      _, d -> {:cont, d}
    end) == 0
  end
end
