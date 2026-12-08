defmodule Actuator.Authoring.Vocabulary.Things do
  @moduledoc """
  The things a target API talks about, read from its OpenAPI document: one
  per first path segment (`/lights/{id}/state` is the thing `light`), with
  the operation that reads it (`get`, the shortest GET), the operation that
  changes it (`put`: PUT, POST or PATCH), the fields its GET reports and the
  fields its PUT accepts.
  """

  @synonyms %{
    "lamp" => "light",
    "bulb" => "light",
    "detector" => "sensor",
    "occupancy" => "sensor"
  }

  @numbers %{
    "one" => 1,
    "two" => 2,
    "three" => 3,
    "four" => 4,
    "five" => 5,
    "six" => 6,
    "seven" => 7,
    "eight" => 8,
    "nine" => 9,
    "ten" => 10,
    "fifteen" => 15,
    "twenty" => 20,
    "thirty" => 30,
    "sixty" => 60
  }

  @type op :: %{
          id: String.t(),
          method: String.t(),
          path: String.t(),
          params: [String.t()],
          body: %{String.t() => map},
          required: [String.t()]
        }
  @type thing :: %{
          name: String.t(),
          spec: String.t(),
          get: op | nil,
          put: op | nil,
          ops: [op],
          fields: %{String.t() => map},
          set: %{String.t() => map}
        }
  @type kv :: %{field: String.t(), value: String.t(), type: String.t()}

  @doc "The things of a decoded OpenAPI document; `spec` is the catalog name of the document."
  @spec from_spec(String.t(), map) :: [thing]
  def from_spec(spec, %{"paths" => paths}) do
    paths
    |> Enum.sort()
    |> Enum.flat_map(fn {path, item} ->
      for {m, op} <- Enum.sort(item || %{}), m in ~w(get put post patch delete), do: {path, m, op}
    end)
    |> Enum.reduce(%{}, fn {path, m, op}, by ->
      case path |> String.split("/", trim: true) |> List.first() do
        nil ->
          by

        "{" <> _ ->
          by

        seg ->
          Map.update(by, singular(seg), new_thing(singular(seg), spec), & &1)
          |> add(singular(seg), path, m, op)
      end
    end)
    |> Map.values()
    |> Enum.sort_by(& &1.name)
  end

  def from_spec(_spec, _doc), do: []

  @doc "The thing some words name: synonyms and plurals folded."
  @spec find([thing], String.t()) :: thing | nil
  def find(things, text) do
    words =
      text
      |> String.downcase()
      |> String.replace(~r/[^a-z ]/, " ")
      |> String.split(~r/\s+/, trim: true)
      |> Enum.map(fn w ->
        w = singular(w)
        singular(Map.get(@synonyms, w, w))
      end)

    Enum.find(things, &(&1.name in words))
  end

  @doc "`k=v` against the thing's fields, or a bare value against its writable enum."
  @spec kv(thing, String.t()) :: kv | nil
  def kv(thing, text) do
    schemas = Map.merge(thing.fields, thing.set)

    case Regex.run(~r/^\s*([\w-]+)\s*=\s*"?(.+?)"?\s*$/, text) do
      [_, field, value] ->
        case schemas[field] do
          nil -> nil
          schema -> %{field: field, value: value, type: type_of(schema)}
        end

      nil ->
        v = String.trim(text)

        Enum.find_value(thing.set, fn {field, schema} ->
          if v in (schema["enum"] || []), do: %{field: field, value: v, type: "enumeration"}
        end)
    end
  end

  @doc "The other value of a two-valued enum field, else nil."
  @spec other(thing, String.t(), String.t()) :: String.t() | nil
  def other(thing, field, value) do
    case get_in(thing.set, [field, "enum"]) || get_in(thing.fields, [field, "enum"]) do
      [_, _] = two -> Enum.find(two, &(&1 != value))
      _ -> nil
    end
  end

  @doc "A spoken duration as an Anemos one: `ten minutes` → `10min`."
  @spec duration(String.t()) :: {:ok, String.t()} | :error
  def duration(text) do
    case Regex.run(
           ~r/^\s*(\d+|[a-z]+)\s*(ms|s|secs?|seconds?|m|mins?|minutes?|h|hrs?|hours?|d|days?)\s*$/i,
           String.downcase(text)
         ) do
      [_, n, unit] ->
        n = @numbers[n] || n

        if is_integer(n) or Regex.match?(~r/^\d+$/, n) do
          {:ok, "#{n}#{unit(unit)}"}
        else
          :error
        end

      nil ->
        :error
    end
  end

  defp unit("ms"), do: "ms"
  defp unit("s" <> _), do: "s"
  defp unit("m" <> _), do: "min"
  defp unit("h" <> _), do: "h"
  defp unit("d" <> _), do: "d"

  defp singular(w), do: String.replace_suffix(w, "s", "")

  defp new_thing(name, spec),
    do: %{name: name, spec: spec, get: nil, put: nil, ops: [], fields: %{}, set: %{}}

  defp add(by, name, path, m, op) do
    o = operation(path, m, op)

    Map.update!(by, name, fn t ->
      t = %{t | ops: t.ops ++ [o]}

      cond do
        m == "get" ->
          fields = Map.merge(t.fields, response_fields(op))
          get = if t.get == nil or byte_size(path) < byte_size(t.get.path), do: o, else: t.get
          %{t | fields: fields, get: get}

        m in ~w(put post patch) ->
          %{t | put: o, set: Map.merge(t.set, o.body)}

        true ->
          t
      end
    end)
  end

  defp operation(path, m, op) do
    body = get_in(op, ["requestBody", "content", "application/json", "schema"]) || %{}

    %{
      id: op["operationId"] || m <> path,
      method: m,
      path: path,
      params: for(%{"in" => "path", "name" => n} <- op["parameters"] || [], do: n),
      body: body["properties"] || %{},
      required: body["required"] || []
    }
  end

  defp response_fields(op) do
    get_in(op, ["responses", "200", "content", "application/json", "schema", "properties"]) || %{}
  end

  defp type_of(%{"enum" => _}), do: "enumeration"
  defp type_of(%{"type" => "boolean"}), do: "boolean"
  defp type_of(%{"type" => t}) when t in ~w(integer number), do: t
  defp type_of(_), do: "string"
end
