defmodule Actuator.ApiSpecs.Swagger2Test do
  use ExUnit.Case, async: true

  alias Actuator.ApiSpecs.{ApiSpec, Swagger2}
  alias Actuator.Authoring.Template

  @swagger ~s({
    "swagger": "2.0",
    "info": {"title": "Pods", "version": "v1"},
    "host": "cluster.local:6443",
    "basePath": "/api",
    "schemes": ["https", "http"],
    "consumes": ["application/json"],
    "produces": ["application/json"],
    "parameters": {"ns": {"name": "namespace", "in": "path", "required": true, "type": "string"}},
    "paths": {
      "/v1/namespaces/{namespace}/pods/{name}": {
        "parameters": [{"$ref": "#/parameters/ns"}],
        "put": {
          "operationId": "replacePod",
          "parameters": [
            {"name": "name", "in": "path", "required": true, "type": "string"},
            {"name": "body", "in": "body", "required": true, "schema": {"$ref": "#/definitions/Pod"}},
            {"name": "dryRun", "in": "query", "type": "string", "enum": ["All"]}
          ],
          "responses": {"200": {"description": "OK", "schema": {"$ref": "#/definitions/Pod"}}}
        }
      },
      "/v1/login": {
        "post": {
          "operationId": "login",
          "consumes": ["application/x-www-form-urlencoded"],
          "parameters": [{"name": "user", "in": "formData", "required": true, "type": "string"}],
          "responses": {"204": {"description": "No content"}}
        }
      }
    },
    "definitions": {
      "Pod": {"type": "object", "required": ["phase"], "properties": {"phase": {"type": "string", "enum": ["Running", "Stopped"]}, "owner": {"$ref": "#/definitions/Owner"}}},
      "Owner": {"type": "string"}
    },
    "securityDefinitions": {"BearerToken": {"type": "apiKey", "name": "authorization", "in": "header"}}
  })

  test "a Swagger 2.0 document decodes as OpenAPI 3" do
    assert {:ok, doc} = ApiSpec.decode(@swagger)
    assert doc["openapi"] == "3.0.3"
    assert doc["servers"] == [%{"url" => "https://cluster.local:6443/api"}]

    assert get_in(doc, ["components", "schemas", "Pod", "properties", "owner", "$ref"]) ==
             "#/components/schemas/Owner"

    assert get_in(doc, ["components", "securitySchemes", "BearerToken", "type"]) == "apiKey"
    refute Map.has_key?(doc, "swagger") or Map.has_key?(doc, "definitions")

    put = get_in(doc, ["paths", "/v1/namespaces/{namespace}/pods/{name}", "put"])

    assert get_in(put, ["requestBody", "content", "application/json", "schema", "$ref"]) ==
             "#/components/schemas/Pod"

    assert put["requestBody"]["required"] == true

    assert [
             %{"name" => "name", "in" => "path", "schema" => %{"type" => "string"}},
             %{
               "name" => "dryRun",
               "in" => "query",
               "schema" => %{"type" => "string", "enum" => ["All"]}
             }
           ] = put["parameters"]

    assert get_in(put, ["responses", "200", "content", "application/json", "schema", "$ref"]) ==
             "#/components/schemas/Pod"

    assert [%{"$ref" => "#/components/parameters/ns"}] =
             get_in(doc, ["paths", "/v1/namespaces/{namespace}/pods/{name}", "parameters"])

    assert get_in(doc, ["components", "parameters", "ns", "schema", "type"]) == "string"

    login = get_in(doc, ["paths", "/v1/login", "post"])

    assert get_in(login, [
             "requestBody",
             "content",
             "application/x-www-form-urlencoded",
             "schema",
             "required"
           ]) == ["user"]
  end

  test "the changeset accepts it and the base URL comes from host, basePath and schemes" do
    cs = ApiSpec.changeset(%ApiSpec{}, %{"name" => "pods", "source" => @swagger})
    assert cs.valid?
    assert Ecto.Changeset.get_field(cs, :base_url) == "https://cluster.local:6443/api"
    assert ApiSpec.describe_source(@swagger) =~ "2 operations"
  end

  test "a body schema given by reference yields slots from the referenced definition" do
    {:ok, doc} = ApiSpec.decode(@swagger)
    op = ApiSpec.operation(%ApiSpec{source: @swagger}, "replacePod")
    t = Template.from_operation("pods", doc, op)

    assert Enum.map(t.slots, &{&1.name, &1.in}) == [
             {"namespace", :path},
             {"name", :path},
             {"phase", :body}
           ]

    assert %{"enum" => ["Running", "Stopped"]} = Enum.find(t.slots, &(&1.name == "phase")).schema
    assert t.response["required"] == ["phase"]
  end

  test "a document that is neither is still refused" do
    assert {:error, _} =
             Swagger2.to_openapi3(%{"nope" => 1})
             |> then(&if(&1["openapi"], do: {:ok, &1}, else: {:error, :no}))

    cs = ApiSpec.changeset(%ApiSpec{}, %{"name" => "x", "source" => ~s({"info": {}})})
    refute cs.valid?
  end
end
