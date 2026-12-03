defmodule Actuator.Authoring.Catalog do
  @moduledoc """
  The catalog directory the author composes from (PRD PR-16, D10): one
  repository, one directory per kind.

      specs/      OpenAPI 3 documents, JSON or YAML, named by file stem
      terms/      YANG modules whose typedefs are the vocabulary
      actions/    reusable action blocks, `.action` files
      scenarios/  Gherkin features, `.feature` files, by stem
      drawings/   drawing elements: one `<symbol>` per `.svg`, by stem

  Loading never raises. A file that does not parse goes in `skipped` with
  its reason and the rest still load.
  """

  alias Actuator.ApiSpecs.ApiSpec

  defstruct path: nil,
            specs: %{},
            terms: %{},
            actions: %{},
            scenarios: %{},
            drawings: %{},
            skipped: []

  @type t :: %__MODULE__{
          path: Path.t() | nil,
          specs: %{String.t() => map()},
          terms: %{String.t() => ExYang.Model.Typedef.t()},
          actions: %{String.t() => String.t()},
          scenarios: %{String.t() => Actuator.Scenarios.Gherkin.Feature.t()},
          drawings: %{String.t() => String.t()},
          skipped: [{Path.t(), String.t()}]
        }

  @doc "The configured catalog path."
  @spec default_path() :: Path.t()
  def default_path do
    Application.fetch_env!(:actuator, Actuator.Authoring) |> Keyword.fetch!(:catalog_path)
  end

  @doc "Loads a catalog directory. An absent directory loads as empty."
  @spec load(Path.t()) :: t
  def load(path) do
    {specs, s1} = load_kind(path, "specs", ~w(.json .yaml .yml), &load_spec/1)
    {terms, s2} = load_kind(path, "terms", ~w(.yang), &load_terms/1)
    {actions, s3} = load_kind(path, "actions", ~w(.action), &load_action/1)
    {scenarios, s4} = load_kind(path, "scenarios", ~w(.feature), &load_feature/1)
    {drawings, s5} = load_kind(path, "drawings", ~w(.svg), &load_symbol/1)

    %__MODULE__{
      path: path,
      specs: Map.new(specs),
      terms: terms |> Enum.flat_map(fn {_, typedefs} -> typedefs end) |> Map.new(),
      actions: Map.new(actions),
      scenarios: Map.new(scenarios),
      drawings: Map.new(drawings),
      skipped: s1 ++ s2 ++ s3 ++ s4 ++ s5
    }
  end

  @doc "Pulls the catalog repository. Fails when `path` is not a git repository."
  @spec update(Path.t()) :: :ok | {:error, String.t()}
  def update(path) do
    case System.cmd("git", ["-C", path, "pull", "--ff-only"],
           stderr_to_stdout: true,
           env: [{"GIT_TERMINAL_PROMPT", "0"}]
         ) do
      {_, 0} -> :ok
      {out, _} -> {:error, String.trim(out)}
    end
  end

  @doc "The git revision the catalog directory is at (its own repository or the one enclosing it), or `-`."
  @spec revision(t) :: String.t()
  def revision(%__MODULE__{path: path}) when is_binary(path) do
    case System.cmd("git", ["-C", path, "rev-parse", "HEAD"], stderr_to_stdout: true) do
      {out, 0} -> String.trim(out)
      _ -> "-"
    end
  rescue
    ErlangError -> "-"
  end

  def revision(_), do: "-"

  @doc "The catalog name of a file: its stem."
  @spec spec_name(Path.t()) :: String.t()
  def spec_name(path), do: Path.basename(path, Path.extname(path))

  defp load_kind(path, dir, exts, loader) do
    Path.join(path, dir)
    |> File.ls()
    |> case do
      {:ok, files} -> files
      {:error, _} -> []
    end
    |> Enum.sort()
    |> Enum.filter(&(Path.extname(&1) in exts))
    |> Enum.map(&Path.join([path, dir, &1]))
    |> Enum.reduce({[], []}, fn file, {ok, skipped} ->
      case File.read(file) do
        {:ok, text} ->
          case loader.(text) do
            {:ok, value} -> {[{spec_name(file), value} | ok], skipped}
            {:error, reason} -> {ok, [{file, reason} | skipped]}
          end

        {:error, reason} ->
          {ok, [{file, inspect(reason)} | skipped]}
      end
    end)
    |> then(fn {ok, skipped} -> {Enum.reverse(ok), Enum.reverse(skipped)} end)
  end

  defp load_spec(text) do
    with {:ok, doc} <- ApiSpec.decode(text),
         [_ | _] <- ApiSpec.operations(doc) do
      {:ok, doc}
    else
      [] -> {:error, "no operations"}
      {:error, reason} -> {:error, reason}
    end
  end

  defp load_symbol(text) do
    trimmed = String.trim(text)

    cond do
      not String.starts_with?(trimmed, "<symbol") -> {:error, "not a <symbol> element"}
      String.contains?(trimmed, "<script") -> {:error, "scripts are not drawing elements"}
      true -> {:ok, trimmed}
    end
  end

  defp load_feature(text) do
    case Actuator.Scenarios.Gherkin.parse(text) do
      {:ok, feature} -> {:ok, feature}
      {:error, {line, msg}} -> {:error, "line #{line}: #{msg}"}
    end
  end

  defp load_terms(text) do
    case ExYang.parse(text) do
      {:ok, %ExYang.Model.Module{typedefs: typedefs}} -> {:ok, Map.new(typedefs, &{&1.name, &1})}
      {:error, reason} -> {:error, inspect(reason)}
    end
  end

  defp load_action(text), do: {:ok, text}
end
