defmodule Actuator.Authoring.Catalog do
  @moduledoc """
  The catalog directory the author composes from (PRD PR-16, D10): one
  repository, one directory per kind.

      specs/      OpenAPI 3 documents, JSON or YAML, named by file stem
      vocabulary/ the Common Interaction Vocabulary CSV and a synonyms overlay
      terms/      YANG modules whose typedefs are the vocabulary
      actions/    reusable action blocks, `.action` files
      scenarios/  Gherkin features, `.feature` files, by stem
      drawings/   drawing elements: one `<symbol>` per `.svg`, by stem

  Loading never raises. A file that does not parse goes in `skipped` with
  its reason and the rest still load.
  """

  alias Actuator.ApiSpecs.ApiSpec
  alias Actuator.Authoring.Vocabulary.Civ

  defstruct path: nil,
            civ: nil,
            specs: %{},
            modules: %{},
            terms: %{},
            actions: %{},
            scenarios: %{},
            drawings: %{},
            skipped: []

  @type t :: %__MODULE__{
          path: Path.t() | nil,
          civ: Civ.t() | nil,
          specs: %{String.t() => map()},
          modules: %{String.t() => String.t()},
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
    {modules, _} = load_kind(path, "terms", ~w(.yang), &{:ok, &1})
    {actions, s3} = load_kind(path, "actions", ~w(.action), &load_action/1)
    {scenarios, s4} = load_kind(path, "scenarios", ~w(.feature), &load_feature/1)
    {drawings, s5} = load_kind(path, "drawings", ~w(.svg), &load_symbol/1)

    vocab = Path.join(path, "vocabulary")

    {civ, s6} =
      case {File.dir?(vocab), Civ.load(vocab)} do
        {_, {:ok, civ}} -> {civ, []}
        {false, _} -> {nil, []}
        {true, {:error, reason}} -> {nil, [{vocab, reason}]}
      end

    %__MODULE__{
      path: path,
      civ: civ,
      specs: Map.new(specs),
      modules: Map.new(modules),
      terms: terms |> Enum.flat_map(fn {_, typedefs} -> typedefs end) |> Map.new(),
      actions: Map.new(actions),
      scenarios: Map.new(scenarios),
      drawings: Map.new(drawings),
      skipped: s1 ++ s2 ++ s3 ++ s4 ++ s5 ++ s6
    }
  end

  @doc """
  Adds what the database holds (`Actuator.ApiSpecs`, `Actuator.YangModules`:
  the admin uploaders) to `specs`, `modules` and `terms`. A stored spec or
  module wins over a catalog file of the same name: it is the one the
  deployment binds to. Needs the repo; `load/1` does not.
  """
  @spec with_stored(t) :: t
  def with_stored(%__MODULE__{} = catalog) do
    specs =
      for spec <- Actuator.ApiSpecs.list_api_specs(),
          {:ok, doc} <- [load_spec(spec.source)],
          into: %{},
          do: {spec.name, doc}

    modules = Actuator.YangModules.list_yang_modules()

    terms =
      for m <- modules, {:ok, typedefs} <- [load_terms(m.source)], reduce: %{} do
        acc -> Map.merge(acc, typedefs)
      end

    %{
      catalog
      | specs: Map.merge(catalog.specs, specs),
        modules: Map.merge(catalog.modules, Map.new(modules, &{&1.name, &1.source})),
        terms: Map.merge(catalog.terms, terms)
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

  defp load_symbol(text), do: sanitize_symbol(text)

  @symbol_elements ~w(symbol path rect circle ellipse line polyline polygon g title)
  @doc """
  A drawing element is one `<symbol>` holding shapes only: #{Enum.join(@symbol_elements, ", ")}.
  No other element, no `on*` attribute, no `href`. The element is re-serialised
  from the parsed tree, so what the page inlines is what was checked.
  """
  @spec sanitize_symbol(String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def sanitize_symbol(text) when is_binary(text) do
    try do
      {root, rest} = :xmerl_scan.string(String.to_charlist(String.trim(text)), quiet: true)

      with :ok <- if(rest == [], do: :ok, else: {:error, "more than one element"}),
           {:ok, tree} <- check_element(root) do
        {:ok, serialize(tree)}
      end
    catch
      :exit, _ -> {:error, "not well-formed XML"}
      _, _ -> {:error, "not well-formed XML"}
    end
  end

  defp check_element({:xmlElement, name, _, _, _, parents, _, attrs, content, _, _, _}) do
    tag = Atom.to_string(name)

    cond do
      parents == [] and tag != "symbol" -> {:error, "not a <symbol> element"}
      tag not in @symbol_elements -> {:error, "element <#{tag}> is not a drawing element"}
      true -> check_attrs_and_children(tag, attrs, content)
    end
  end

  defp check_attrs_and_children(tag, attrs, content) do
    attrs =
      for {:xmlAttribute, name, _, _, _, _, _, _, value, _} <- attrs,
          do: {Atom.to_string(name), to_string(value)}

    bad =
      Enum.find(attrs, fn {n, _} ->
        String.starts_with?(String.downcase(n), "on") or
          String.downcase(n) in ["href", "xlink:href"]
      end)

    with nil <- bad,
         {:ok, children} <- check_children(content) do
      {:ok, {tag, attrs, children}}
    else
      {n, _} when is_binary(n) -> {:error, "attribute #{n} is not allowed"}
      {:error, _} = e -> e
    end
  end

  defp check_children(content) do
    Enum.reduce_while(content, {:ok, []}, fn
      {:xmlText, _, _, _, chars, _}, {:ok, acc} ->
        {:cont, {:ok, [{:text, to_string(chars)} | acc]}}

      {:xmlElement, _, _, _, _, _, _, _, _, _, _, _} = el, {:ok, acc} ->
        case check_element(el) do
          {:ok, tree} -> {:cont, {:ok, [tree | acc]}}
          error -> {:halt, error}
        end

      _, {:ok, acc} ->
        {:cont, {:ok, acc}}
    end)
    |> case do
      {:ok, acc} -> {:ok, Enum.reverse(acc)}
      error -> error
    end
  end

  defp serialize({:text, chars}), do: chars |> String.trim() |> escape()

  defp serialize({tag, attrs, children}) do
    attr_text =
      Enum.map_join(attrs, "", fn {n, v} -> ~s( #{n}="#{escape(v)}") end)

    "<#{tag}#{attr_text}>" <> Enum.map_join(children, "", &serialize/1) <> "</#{tag}>"
  end

  defp escape(text),
    do: text |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()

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
