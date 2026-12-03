defmodule Actuator.ApiSpecs.Swagger2 do
  @moduledoc """
  Swagger 2.0 read as OpenAPI 3 (PRD PR-03: any OpenAPI document). The
  conversion covers what Actuator reads: servers from `schemes`, `host` and
  `basePath`; `body` and `formData` parameters as a request body; other
  parameters with their type under `schema`; response schemas under
  `content`; `definitions`, `parameters`, `responses` and
  `securityDefinitions` under `components`, with every `$ref` rewritten.
  The source stays stored as given; only the decoded form is converted.
  """

  @param_schema_keys ~w(type format items enum default minimum maximum pattern minLength maxLength collectionFormat allowEmptyValue)

  @doc "The OpenAPI 3 form of a Swagger 2.0 document."
  @spec to_openapi3(map) :: map
  def to_openapi3(%{"swagger" => _} = doc) do
    consumes = doc["consumes"] || ["application/json"]
    produces = doc["produces"] || ["application/json"]

    components =
      %{}
      |> put_present("schemas", doc["definitions"])
      |> put_present(
        "parameters",
        doc["parameters"] && Map.new(doc["parameters"], fn {k, p} -> {k, parameter(p)} end)
      )
      |> put_present(
        "responses",
        doc["responses"] && Map.new(doc["responses"], fn {k, r} -> {k, response(r, produces)} end)
      )
      |> put_present(
        "securitySchemes",
        doc["securityDefinitions"] &&
          Map.new(doc["securityDefinitions"], fn {k, s} -> {k, security(s)} end)
      )

    doc
    |> Map.drop(
      ~w(swagger host basePath schemes consumes produces definitions parameters responses securityDefinitions)
    )
    |> Map.put("openapi", "3.0.3")
    |> put_present("servers", servers(doc))
    |> Map.put(
      "paths",
      paths(doc["paths"], consumes, produces)
    )
    |> put_present("components", if(components == %{}, do: nil, else: components))
    |> rewrite_refs()
  end

  def to_openapi3(doc), do: doc

  # Anything but an object is left for the OpenAPI check to refuse.
  defp paths(paths, consumes, produces) when is_map(paths),
    do: Map.new(paths, fn {p, item} -> {p, path_item(item, consumes, produces)} end)

  defp paths(nil, _consumes, _produces), do: %{}
  defp paths(other, _consumes, _produces), do: other

  defp servers(%{"host" => host} = doc) when is_binary(host) do
    scheme = List.first(doc["schemes"] || []) || "https"
    [%{"url" => "#{scheme}://#{host}#{doc["basePath"] || ""}"}]
  end

  defp servers(_), do: nil

  defp path_item(item, _consumes, _produces) when not is_map(item), do: item

  defp path_item(item, consumes, produces) do
    {ops, rest} = Map.split(item, ~w(get put post delete options head patch trace))

    rest
    |> Map.merge(Map.new(ops, fn {m, op} -> {m, operation(op, consumes, produces)} end))
    |> then(fn item ->
      case item["parameters"] do
        nil -> item
        params -> Map.put(item, "parameters", Enum.map(params, &parameter/1))
      end
    end)
  end

  defp operation(op, consumes, produces) when is_map(op) do
    {body, others} = Enum.split_with(op["parameters"] || [], &(&1["in"] in ["body", "formData"]))
    op_consumes = op["consumes"] || consumes
    op_produces = op["produces"] || produces

    op
    |> Map.drop(~w(consumes produces parameters))
    |> put_present("parameters", if(others == [], do: nil, else: Enum.map(others, &parameter/1)))
    |> put_present("requestBody", request_body(body, op_consumes))
    |> Map.put(
      "responses",
      Map.new(op["responses"] || %{}, fn {code, r} -> {code, response(r, op_produces)} end)
    )
  end

  defp request_body([], _consumes), do: nil

  defp request_body([%{"in" => "body"} = p | _], consumes) do
    %{
      "required" => p["required"] == true,
      "content" => Map.new(consumes, &{&1, %{"schema" => p["schema"] || %{}}})
    }
    |> put_present("description", p["description"])
  end

  defp request_body(form, _consumes) do
    schema = %{
      "type" => "object",
      "properties" => Map.new(form, fn p -> {p["name"], Map.take(p, @param_schema_keys)} end)
    }

    required = for %{"required" => true, "name" => n} <- form, do: n
    schema = if required == [], do: schema, else: Map.put(schema, "required", required)

    %{
      "required" => required != [],
      "content" => %{"application/x-www-form-urlencoded" => %{"schema" => schema}}
    }
  end

  # `$ref` parameters stay references; the rest move their type under `schema`.
  defp parameter(%{"$ref" => _} = p), do: p

  defp parameter(p) when is_map(p) do
    {schema_keys, rest} = Map.split(p, @param_schema_keys)
    schema = p["schema"] || schema_keys
    rest |> Map.delete("schema") |> Map.put("schema", schema)
  end

  defp response(%{"$ref" => _} = r, _produces), do: r

  defp response(r, produces) when is_map(r) do
    case Map.pop(r, "schema") do
      {nil, r} -> r
      {schema, r} -> Map.put(r, "content", Map.new(produces, &{&1, %{"schema" => schema}}))
    end
  end

  defp security(%{"type" => "basic"} = s),
    do: s |> Map.put("type", "http") |> Map.put("scheme", "basic")

  defp security(s), do: s

  @ref_map %{
    "#/definitions/" => "#/components/schemas/",
    "#/parameters/" => "#/components/parameters/",
    "#/responses/" => "#/components/responses/"
  }

  defp rewrite_refs(%{} = m) do
    Map.new(m, fn
      {"$ref", "#/" <> _ = ref} ->
        {"$ref",
         Enum.reduce(@ref_map, ref, fn {from, to}, r -> String.replace_prefix(r, from, to) end)}

      {k, v} ->
        {k, rewrite_refs(v)}
    end)
  end

  defp rewrite_refs(list) when is_list(list), do: Enum.map(list, &rewrite_refs/1)
  defp rewrite_refs(other), do: other

  defp put_present(map, _key, nil), do: map
  defp put_present(map, key, value), do: Map.put(map, key, value)
end
