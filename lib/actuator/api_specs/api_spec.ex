defmodule Actuator.ApiSpecs.ApiSpec do
  @moduledoc """
  An OpenAPI document stored as given (JSON or YAML, 3.x or Swagger 2.0,
  which `decode/1` reads as 3.x) plus the connection
  details a client needs: `base_url` (defaults to the spec's first server) and
  an optional `secret_name`, whose value is sent as `Authorization`. Neither
  is required to store a document. Decoding goes through
  `Actuator.ApiSpecs.DocumentCache`, once per distinct source.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @typedoc "One operation from `paths`."
  @type operation :: %{id: String.t(), method: String.t(), path: String.t(), summary: String.t()}

  schema "api_specs" do
    field :name, :string
    field :source, :string
    field :base_url, :string
    field :secret_name, :string
    field :secret_value, :string, virtual: true, redact: true

    timestamps(type: :utc_datetime)
  end

  @name_format ~r/^[a-z0-9][a-z0-9-]*$/
  @methods ~w(get put post delete options head patch trace)

  @doc """
  Validates name, that `source` is an OpenAPI 3 document with paths, fills
  `base_url` from the spec when blank, and requires a `secret_name` when a
  `secret_value` is given. The value is locked by `Actuator.ApiSpecs` and
  is never a column.
  """
  @spec changeset(t, map) :: Ecto.Changeset.t()
  def changeset(spec, attrs) do
    spec
    |> cast(attrs, [:name, :source, :base_url, :secret_name, :secret_value])
    |> validate_required([:name, :source])
    |> validate_format(:name, @name_format,
      message: "must be lowercase letters, digits, and dashes"
    )
    |> validate_format(:secret_name, @name_format,
      message: "must be lowercase letters, digits, and dashes"
    )
    |> validate_secret_value()
    |> validate_document()
    |> unique_constraint(:name)
  end

  @doc """
  Decodes the stored source. JSON first, then YAML.

      iex> ApiSpec.decode(~s({"openapi": "3.0.0", "paths": {}}))
      {:ok, %{"openapi" => "3.0.0", "paths" => %{}}}
      iex> ApiSpec.decode("openapi: 3.0.0\\npaths: {}\\n")
      {:ok, %{"openapi" => "3.0.0", "paths" => %{}}}
      iex> ApiSpec.decode("[1]")
      {:error, "document must be an object"}
  """
  @spec decode(String.t()) :: {:ok, map} | {:error, String.t()}
  def decode(source) when is_binary(source) do
    Actuator.ApiSpecs.DocumentCache.fetch(source, fn -> do_decode(source) end)
  end

  defp do_decode(source) do
    case Jason.decode(source) do
      {:ok, %{} = doc} ->
        {:ok, Actuator.ApiSpecs.Swagger2.to_openapi3(doc)}

      {:ok, _} ->
        {:error, "document must be an object"}

      {:error, _} ->
        case YamlElixir.read_from_string(source) do
          {:ok, %{} = doc} -> {:ok, Actuator.ApiSpecs.Swagger2.to_openapi3(doc)}
          {:ok, _} -> {:error, "document must be a mapping"}
          {:error, %{message: m}} -> {:error, "not JSON, and YAML failed: #{m}"}
        end
    end
  end

  @doc "The decoded document. Raises if it does not decode; the changeset guarantees it does."
  @spec document(t) :: map
  def document(%__MODULE__{source: source}) do
    {:ok, doc} = decode(source)
    doc
  end

  @doc """
  Operations in path order. `id` is `operationId` or `METHOD path` when absent.

      iex> ApiSpec.operations(%{"paths" => %{"/ping" => %{"post" => %{"operationId" => "ping", "summary" => "Ping"}, "get" => %{}}}})
      [
        %{id: "GET /ping", method: "get", path: "/ping", summary: ""},
        %{id: "ping", method: "post", path: "/ping", summary: "Ping"}
      ]
      iex> ApiSpec.operations(%{})
      []
  """
  @spec operations(t | map) :: [operation]
  def operations(%__MODULE__{} = spec), do: spec |> document() |> operations()

  def operations(%{"paths" => paths}) when is_map(paths) do
    for {path, item} <- Enum.sort(paths),
        is_map(item),
        {method, op} <- Enum.sort(item),
        method in @methods,
        is_map(op) do
      %{
        id: op["operationId"] || "#{String.upcase(method)} #{path}",
        method: method,
        path: path,
        summary: op["summary"] || op["description"] || ""
      }
    end
  end

  def operations(_), do: []

  @inline_limit 256_000

  @doc "The largest source the admin pages render inline; above it, pages summarise and offer a download."
  @spec inline_limit() :: pos_integer
  def inline_limit, do: @inline_limit

  @doc "One line about a source: its size and operation count."
  @spec describe_source(String.t() | nil) :: String.t()
  def describe_source(nil), do: "no source"

  def describe_source(source) when is_binary(source) do
    size = byte_size(source)

    mb =
      if size >= 1_000_000,
        do: "#{Float.round(size / 1_000_000, 1)} MB",
        else: "#{div(size, 1_000)} kB"

    ops =
      case decode(source) do
        {:ok, doc} -> "#{length(operations(doc))} operations"
        _ -> "does not parse"
      end

    "Source: #{mb}, #{ops}."
  end

  @doc "One operation by id, or `nil`."
  @spec operation(t, String.t()) :: operation | nil
  def operation(%__MODULE__{} = spec, id), do: spec |> operations() |> Enum.find(&(&1.id == id))

  defp validate_document(changeset) do
    with source when is_binary(source) <- get_field(changeset, :source),
         {:ok, doc} <- decode(source),
         :ok <- check_openapi(doc) do
      default_base_url(changeset, doc)
    else
      nil -> changeset
      {:error, msg} -> add_error(changeset, :source, msg)
    end
  end

  defp check_openapi(%{"openapi" => "3." <> _, "paths" => paths}) when is_map(paths), do: :ok
  defp check_openapi(%{"openapi" => "3." <> _}), do: {:error, "paths must be an object"}

  defp check_openapi(%{"openapi" => v}),
    do: {:error, "only OpenAPI 3.x is supported, got #{inspect(v)}"}

  defp check_openapi(_), do: {:error, "missing openapi version"}

  defp default_base_url(changeset, doc) do
    case {get_field(changeset, :base_url), doc} do
      {nil, %{"servers" => [%{"url" => url} | _]}} -> put_change(changeset, :base_url, url)
      {"", %{"servers" => [%{"url" => url} | _]}} -> put_change(changeset, :base_url, url)
      _ -> changeset
    end
  end

  # A value can only be stored under a name; the value itself never reaches the row.
  defp validate_secret_value(changeset) do
    case {get_change(changeset, :secret_value), get_field(changeset, :secret_name)} do
      {value, nil} when is_binary(value) and value != "" ->
        add_error(changeset, :secret_name, "is required to store a secret value")

      _ ->
        changeset
    end
  end
end
