defmodule Actuator.ApiSpecsFixtures do
  @moduledoc "Test fixtures for `Actuator.ApiSpecs`."

  @yaml """
  openapi: 3.0.3
  info: {title: Lights, version: "1"}
  servers:
    - url: http://lights.local/api
  paths:
    /devices/{id}/state:
      put:
        operationId: setState
        summary: Set a device's state
    /devices:
      get:
        operationId: listDevices
  """

  @doc "A valid OpenAPI 3 JSON document with enough paths to exceed `bytes` in size."
  @spec large_json(pos_integer) :: String.t()
  def large_json(bytes) do
    per_path = 160
    n = div(bytes, per_path) + 1

    paths =
      Map.new(1..n, fn i ->
        {"/resources/r#{i}/state",
         %{
           "put" => %{
             "operationId" => "set#{i}",
             "summary" => String.duplicate("A long summary for operation #{i}. ", 2)
           }
         }}
      end)

    Jason.encode!(%{
      "openapi" => "3.0.3",
      "info" => %{"title" => "Large", "version" => "1"},
      "servers" => [%{"url" => "http://large.test"}],
      "paths" => paths
    })
  end

  @doc "A valid OpenAPI 3 YAML document above `bytes` in size; YAML reads slowly, which some tests rely on."
  @spec large_yaml(pos_integer) :: String.t()
  def large_yaml(bytes) do
    n = div(bytes, 120) + 1

    paths =
      Enum.map_join(1..n, "", fn i ->
        "  /resources/r#{i}/state:\n    put:\n      operationId: set#{i}\n      summary: A long summary for operation #{i} to pad the document out a little more.\n"
      end)

    "openapi: 3.0.3\ninfo:\n  title: Large\n  version: '1'\nservers:\n  - url: http://large.test\npaths:\n" <>
      paths
  end

  @spec valid_yaml() :: String.t()
  def valid_yaml, do: @yaml

  @doc "The lamp spec from the catalog fixtures, with declared parameters and request body."
  @spec lamp_json() :: String.t()
  def lamp_json, do: File.read!(Path.expand("catalog/specs/lamp.json", __DIR__))

  @doc "The lamp spec with the request body's required list removed: a body but no body slots."
  @spec lazy_lamp_json() :: String.t()
  def lazy_lamp_json do
    lamp_json()
    |> Jason.decode!()
    |> update_in(
      [
        "paths",
        "/devices/{id}/state",
        "put",
        "requestBody",
        "content",
        "application/json",
        "schema"
      ],
      &Map.delete(&1, "required")
    )
    |> Jason.encode!()
  end

  @spec valid_json() :: String.t()
  def valid_json do
    Jason.encode!(%{
      "openapi" => "3.1.0",
      "info" => %{"title" => "Ping", "version" => "1"},
      "paths" => %{"/ping" => %{"post" => %{"operationId" => "ping"}}}
    })
  end

  @spec api_spec_fixture(map) :: Actuator.ApiSpecs.ApiSpec.t()
  def api_spec_fixture(attrs \\ %{}) do
    {:ok, spec} =
      attrs
      |> Enum.into(%{name: "spec-#{System.unique_integer([:positive])}", source: @yaml})
      |> Actuator.ApiSpecs.create_api_spec()

    spec
  end
end
