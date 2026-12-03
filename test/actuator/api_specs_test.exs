defmodule Actuator.ApiSpecsTest do
  use Actuator.DataCase, async: true

  import Actuator.ApiSpecsFixtures
  alias Actuator.ApiSpecs
  alias Actuator.ApiSpecs.ApiSpec

  test "stores YAML, fills base_url from servers, lists operations" do
    spec = api_spec_fixture(%{name: "lights"})
    assert spec.base_url == "http://lights.local/api"

    assert [
             %{id: "listDevices", method: "get", path: "/devices", summary: ""},
             %{
               id: "setState",
               method: "put",
               path: "/devices/{id}/state",
               summary: "Set a device's state"
             }
           ] = ApiSpec.operations(spec)

    assert ApiSpec.operation(spec, "setState").method == "put"
    assert [{%ApiSpec{name: "lights"}, _} | _] = ApiSpecs.all_operations()
  end

  test "stores JSON and keeps an explicit base_url" do
    spec = api_spec_fixture(%{source: valid_json(), base_url: "http://ping.local"})
    assert spec.base_url == "http://ping.local"
    assert [%{id: "ping", method: "post"}] = ApiSpec.operations(spec)
  end

  test "rejects non-OpenAPI-3 documents" do
    for {source, msg} <- [
          {"{\"swagger\": \"2.0\", \"paths\": 5}", "paths must be an object"},
          {"{\"openapi\": \"3.0.0\"}", "paths must be an object"},
          {"just: yaml", "missing openapi version"},
          {"[1, 2]", "document must be"},
          {"{not json: [", "not JSON, and YAML failed"}
        ] do
      assert {:error, cs} = ApiSpecs.create_api_spec(%{name: "x", source: source})
      assert %{source: [got]} = errors_on(cs), source
      assert got =~ msg, "#{source} -> #{got}"
    end
  end

  test "names are unique and lowercase" do
    api_spec_fixture(%{name: "dup"})
    assert {:error, cs} = ApiSpecs.create_api_spec(%{name: "dup", source: valid_yaml()})
    assert %{name: ["has already been taken"]} = errors_on(cs)
    assert {:error, cs} = ApiSpecs.create_api_spec(%{name: "Dup", source: valid_yaml()})
    assert %{name: [_]} = errors_on(cs)
  end

  test "a secret value is locked away and only its name is stored" do
    {:ok, spec} =
      ApiSpecs.create_api_spec(%{
        name: "fw",
        source: valid_yaml(),
        secret_name: "fw-token",
        secret_value: "Bearer s3cret"
      })

    assert spec.secret_name == "fw-token"
    row = Actuator.Repo.get!(ApiSpec, spec.id)
    for {_k, v} <- Map.from_struct(row), is_binary(v), do: refute(v =~ "s3cret")
    assert {:ok, "Bearer s3cret"} = Actuator.Secrets.fetch("fw-token")
  end

  test "a secret value without a name is refused" do
    assert {:error, changeset} =
             ApiSpecs.create_api_spec(%{
               name: "fw",
               source: valid_yaml(),
               secret_value: "Bearer x"
             })

    assert %{secret_name: ["is required to store a secret value"]} = errors_on(changeset)
  end
end
