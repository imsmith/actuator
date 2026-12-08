defmodule Actuator.Authoring.Vocabulary.Civ do
  @moduledoc """
  The Common Interaction Vocabulary (behavior-catalog `catalog-v1.csv`): the
  behaviour ids a heard verb is tightened to, with their synonyms and facets.

  `catalog/vocabulary/` holds the CSV as published and `synonyms.tcl`, an
  overlay of verbs the loop hears that the CSV does not list (`ID verb verb…`
  per line, `#` comments). A facet value such as `none or confirm` is kept as
  its first alternative, `none`, which is what the policy stage decides on.
  """

  defstruct entries: []

  @type entry :: %{
          id: String.t(),
          name: String.t(),
          definition: String.t(),
          synonyms: [String.t()],
          facets: %{String.t() => String.t()}
        }
  @type t :: %__MODULE__{entries: [entry]}

  @doc "Loads a vocabulary directory: every `*.csv` plus `synonyms.tcl`."
  @spec load(Path.t()) :: {:ok, t} | {:error, String.t()}
  def load(dir) do
    with {:ok, files} <- File.ls(dir) |> wrap("cannot read #{dir}"),
         csvs = files |> Enum.filter(&(Path.extname(&1) == ".csv")) |> Enum.sort(),
         false <- csvs == [] && "no csv in #{dir}" do
      entries = Enum.flat_map(csvs, &parse_csv(File.read!(Path.join(dir, &1))))
      overlay = Path.join(dir, "synonyms.tcl")

      entries =
        if File.exists?(overlay), do: apply_overlay(entries, File.read!(overlay)), else: entries

      {:ok, %__MODULE__{entries: entries}}
    else
      {:error, _} = e -> e
      msg when is_binary(msg) -> {:error, msg}
    end
  end

  @doc "The entry for an id."
  @spec get(t | nil, String.t()) :: entry | nil
  def get(nil, _id), do: nil
  def get(%__MODULE__{entries: es}, id), do: Enum.find(es, &(&1.id == id))

  @doc """
  The entry a verb names. Synonyms are matched whole or by their first word;
  across entries the earliest synonym position wins, as the prototype did.
  """
  @spec for_verb(t | nil, String.t()) :: entry | nil
  def for_verb(nil, _word), do: nil

  def for_verb(%__MODULE__{entries: es}, word) do
    w = word |> String.downcase() |> String.trim()

    if w == "" do
      nil
    else
      es
      |> Enum.flat_map(fn e ->
        case Enum.find_index(e.synonyms, &(&1 == w or hd(String.split(&1, " ")) == w)) do
          nil -> []
          i -> [{i, e}]
        end
      end)
      |> Enum.min_by(&elem(&1, 0), fn -> nil end)
      |> case do
        nil -> nil
        {_, e} -> e
      end
    end
  end

  defp wrap({:ok, v}, _), do: {:ok, v}
  defp wrap({:error, _}, msg), do: {:error, msg}

  # ponytail: a CSV reader of our own — quoted fields with doubled quotes, newlines inside quotes
  defp parse_csv(text) do
    [header | rows] = text |> records() |> Enum.reject(&(&1 == [""]))

    rows
    |> Enum.map(&(Enum.zip(header, &1) |> Map.new()))
    |> Enum.filter(&(&1["id"] not in [nil, ""]))
    |> Enum.map(fn r ->
      %{
        id: r["id"],
        name: r["name"] || "",
        definition: r["definition"] || "",
        synonyms: synonyms(r["synonyms"] || ""),
        facets: facets(r["facets"] || "")
      }
    end)
  end

  defp records(text), do: records(text, [], [], false, [])

  defp records("", field, row, _q, acc), do: Enum.reverse([finish(field, row) | acc])

  defp records(<<?", ?", rest::binary>>, f, r, true, acc),
    do: records(rest, [?" | f], r, true, acc)

  defp records(<<?", rest::binary>>, f, r, q, acc), do: records(rest, f, r, not q, acc)

  defp records(<<?,, rest::binary>>, f, r, false, acc),
    do: records(rest, [], [field(f) | r], false, acc)

  defp records(<<?\r, ?\n, rest::binary>>, f, r, false, acc),
    do: records(rest, [], [], false, [finish(f, r) | acc])

  defp records(<<?\n, rest::binary>>, f, r, false, acc),
    do: records(rest, [], [], false, [finish(f, r) | acc])

  defp records(<<c::utf8, rest::binary>>, f, r, q, acc),
    do: records(rest, [<<c::utf8>> | f], r, q, acc)

  defp field(f), do: f |> Enum.reverse() |> IO.iodata_to_binary()
  defp finish(f, r), do: Enum.reverse([field(f) | r])

  # "modify, update, toggle (a stored state), PATCH. Added in v1 …" → words before the first sentence end, parentheticals dropped
  defp synonyms(text) do
    text
    |> String.split(~r/\.\s|\.$/, parts: 2)
    |> hd()
    |> String.replace(~r/\s*\([^)]*\)/, "")
    |> String.split(~r/[,;]\s*/)
    |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
    |> Enum.reject(&(&1 == ""))
  end

  # "reversibility=reversible in most systems; consent=none or confirm" → %{"reversibility" => "reversible", "consent" => "none"}
  defp facets(text) do
    text
    |> String.split(~r/;\s*/)
    |> Enum.flat_map(fn kv ->
      case String.split(kv, "=", parts: 2) do
        [k, v] ->
          [{String.trim(k), v |> String.split(~r/\s+(or|in)\s+|,|\s\(/) |> hd() |> String.trim()}]

        _ ->
          []
      end
    end)
    |> Map.new()
  end

  defp apply_overlay(entries, tcl) do
    extra =
      tcl
      |> String.split("\n")
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 == "" or String.starts_with?(&1, "#")))
      |> Enum.map(fn l ->
        [id | verbs] = String.split(l)
        {id, verbs}
      end)
      |> Map.new()

    Enum.map(entries, fn e -> %{e | synonyms: e.synonyms ++ Map.get(extra, e.id, [])} end)
  end
end
