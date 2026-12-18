defmodule Actuator.Authoring.Template do
  @moduledoc """
  A request template derived from one OpenAPI operation (PRD PR-03, D3).

  Importing a spec yields one template per operation. Its slots are the
  inputs the operation requires: path parameters, required query
  parameters, and the request body's required properties, in that order.
  The author binds slots to trigger fields; `fill/3` renders the request.
  Nothing here sends anything.
  """

  alias __MODULE__.Slot

  defstruct spec: nil, operation: nil, method: nil, path: nil, slots: [], response: nil

  @type t :: %__MODULE__{
          spec: String.t(),
          operation: String.t(),
          method: String.t(),
          path: String.t(),
          slots: [Slot.t()],
          response: map() | nil
        }

  @type request :: %{method: String.t(), path: String.t(), query: map(), body: map() | nil}

  defmodule Slot do
    @moduledoc "One required input of an operation."
    defstruct name: nil, in: :body, required: true, schema: %{}

    @type t :: %__MODULE__{
            name: String.t(),
            in: :path | :query | :body,
            required: boolean,
            schema: map()
          }
  end

  @doc "Derives the template for `operation` (an `ApiSpec.operation()`) from the decoded document."
  @spec from_operation(String.t(), map(), Actuator.ApiSpecs.ApiSpec.operation()) :: t
  def from_operation(spec_name, document, %{id: id, method: method, path: path}) do
    item = get_in(document, ["paths", path]) || %{}
    op = Map.get(item, method, %{})
    params = (Map.get(item, "parameters") || []) ++ (Map.get(op, "parameters") || [])

    params = Enum.map(params, &resolve(&1, document))

    declared =
      for %{"name" => n, "in" => "path"} = p <- params, into: %{}, do: {n, p["schema"] || %{}}

    path_slots =
      for [_, n] <- Regex.scan(~r/\{([^}]+)\}/, path),
          do: %Slot{
            name: n,
            in: :path,
            required: true,
            schema: resolve(Map.get(declared, n, %{}), document)
          }

    query_slots =
      for %{"name" => n, "in" => "query", "required" => true} = p <- params,
          do: %Slot{
            name: n,
            in: :query,
            required: true,
            schema: resolve(p["schema"] || %{}, document)
          }

    request_body = resolve(op["requestBody"], document)

    body_schema =
      (get_in(request_body, ["content", "application/json", "schema"]) || %{})
      |> resolve(document)

    body_slots =
      for n <- Map.get(body_schema, "required") || [],
          do: %Slot{
            name: n,
            in: :body,
            required: true,
            schema: resolve(get_in(body_schema, ["properties", n]) || %{}, document)
          }

    %__MODULE__{
      spec: spec_name,
      operation: id,
      method: method,
      path: path,
      slots: path_slots ++ query_slots ++ body_slots,
      response:
        get_in(op, ["responses", "200", "content", "application/json", "schema"])
        |> resolve(document)
    }
  end

  # A schema given by `$ref` into the document's components, one level deep.
  def resolve(%{"$ref" => "#/" <> path}, document) do
    case get_in(document, String.split(path, "/")) do
      %{} = schema -> schema
      _ -> %{}
    end
  end

  def resolve(schema, _document), do: schema

  @doc """
  Renders the request. `bindings` maps slot name to trigger field; `token`
  holds the field values. Path and query values must be scalars and are
  encoded; body values pass through with their types. Unfilled slots, and
  path or query slots whose value is not a scalar, are returned by name.
  """
  @spec fill(t, %{String.t() => String.t()}, map()) :: {:ok, request} | {:error, [String.t()]}
  def fill(%__MODULE__{} = t, bindings, token) do
    {filled, unfilled} =
      Enum.reduce(t.slots, {[], []}, fn slot, {ok, missing} ->
        field = Map.get(bindings, slot.name, slot.name)

        # A quoted binding is a literal, not a field: `state {"on"}`.
        case literal(field) || Map.fetch(token, field) do
          {:ok, v} when slot.in == :body ->
            {[{slot, v} | ok], missing}

          {:ok, v} when is_binary(v) or is_number(v) or is_boolean(v) ->
            {[{slot, narrow(to_string(v), slot.schema)} | ok], missing}

          _ ->
            {ok, [slot.name | missing]}
        end
      end)

    case Enum.reverse(unfilled) do
      [] -> {:ok, render(t, Enum.reverse(filled))}
      names -> {:error, names}
    end
  end

  defp literal(field) do
    case Regex.run(~r/^"(.*)"$/s, field) do
      [_, v] -> {:ok, v}
      nil -> nil
    end
  end

  @doc """
  Narrows a canonical value to what the slot accepts. The one rule:
  an address with a netmask loses it for an `ipv4` or `ipv6` slot.
  """
  @spec narrow(String.t(), map()) :: String.t()
  # ponytail: one narrowing rule; a table keyed by (term base type, slot format) when a second API needs one
  def narrow(value, %{"format" => fmt}) when fmt in ["ipv4", "ipv6"] do
    value |> String.split("/", parts: 2) |> hd()
  end

  def narrow(value, _schema), do: value

  defp render(t, filled) do
    path =
      Enum.reduce(filled, t.path, fn
        {%Slot{in: :path, name: n}, v}, p ->
          String.replace(p, "{#{n}}", URI.encode(v, &URI.char_unreserved?/1))

        _, p ->
          p
      end)

    query = for {%Slot{in: :query, name: n}, v} <- filled, into: %{}, do: {n, v}
    body = for {%Slot{in: :body, name: n}, v} <- filled, into: %{}, do: {n, v}

    %{method: t.method, path: path, query: query, body: if(body == %{}, do: nil, else: body)}
  end
end
