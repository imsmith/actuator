defmodule Actuator.Artifacts do
  @moduledoc """
  A version as files (PRD PR-17), and files back into a version. The bundle
  is a map of path to contents; `write/2` puts it in a directory for the
  author's version control, and the channel carries the same map (PR-19).

      manifest.tcl              one `key value...` command per line
      action-model.cpn.tcl      the net
      data-model/<module>.yang  the YANG modules the net imports
      bindings.tcl              TRANSITION SPEC OPERATION EFFECT SNAPSHOT|- TIMEOUT_MS {slot field ...}
      specs/<name>.json         the OpenAPI documents the bindings use
      scenarios/<name>.feature  the scenarios the version was accepted with (PR-16)
      author.tcl                the /author loop record, when the version came from /author
      policies.cr               its commonrule policies
      rule.anemos               its Anemos rule
      scenario-results.tcl      one `scenario {NAME} passed|failed {MESSAGE}` per line
      dry-run.tcl               the recorded dry run (PR-11)
      drawings/net.svg          the net, standard graphical form (PR-18)
      drawings/context.svg      the context map

  The manifest names the catalog revision and the SHA-256 of every carried
  spec and module, so a reader can tell what the version was composed from.
  Scenarios and drawings join in S5.
  """

  import Ecto.Query, only: [from: 2]

  alias Actuator.{ApiSpecs, Repo, Transducers, Versions, YangModules}
  alias Actuator.ApiSpecs.ApiSpec
  alias Actuator.Transducers.{Binding, Transducer}
  alias Actuator.Versions.Version
  alias Actuator.YangModules.YangModule

  @type bundle :: %{String.t() => binary}

  # What /author adds to a version (the loop record, the commonrule policies, the Anemos rule).
  @authoring_files ~w(author.tcl policies.cr rule.anemos)

  @type loaded :: %{
          transducer: String.t(),
          number: pos_integer,
          scenarios: String.t() | nil,
          scenario_results: String.t() | nil,
          dry_run: String.t() | nil,
          net_svg: String.t() | nil,
          context_svg: String.t() | nil,
          attrs: map,
          bindings: [map],
          specs: [%{name: String.t(), source: String.t(), secret_name: String.t() | nil}],
          modules: [String.t()],
          author: String.t(),
          approved_by: String.t() | nil,
          label: String.t(),
          manifest: String.t(),
          diagnostics: [String.t()]
        }

  @doc """
  The version's files. `opts[:catalog]` (`%Catalog{}`) names the catalog
  path and revision in the manifest; without it the manifest says `-`.
  """
  @spec bundle(Version.t(), keyword) :: bundle
  def bundle(%Version{} = v, opts \\ []) do
    t = Repo.get!(Transducer, v.transducer_id)
    bindings = Transducers.list_bindings(v)

    specs =
      bindings |> Enum.map(& &1.api_spec) |> Enum.uniq_by(& &1.id) |> Enum.sort_by(& &1.name)

    modules = modules_for(v)

    files =
      %{"action-model.cpn.tcl" => v.source, "bindings.tcl" => encode_bindings(bindings)}
      |> Map.merge(Map.new(specs, &{"specs/#{&1.name}.json", spec_source(&1)}))
      |> Map.merge(Map.new(modules, &{"data-model/#{&1.name}.yang", &1.source}))
      |> Map.merge(records(t, v))
      |> Map.merge(authoring_files(v))
      |> Map.merge(drawings(t, v, bindings, specs, opts[:catalog]))

    files
    |> Map.put("manifest.tcl", manifest(t, v, specs, modules, files, opts[:catalog]))
    |> Map.put("lineage.json", lineage(t, v))
  end

  # Lineage (PRD PR-20): this environment's own entries for the version, as a
  # CloudEvents batch. Not hashed into the manifest: it grows with approval.
  defp lineage(%Transducer{name: name}, %Version{number: number}) do
    name
    |> Actuator.Journal.for_version(number)
    |> Enum.reject(&(&1.topic == "version.lineage"))
    |> Actuator.Journal.Export.to_cloudevents()
    |> Jason.encode!()
  end

  # The acceptance records travel with the version; absent on a legacy (system) version.
  defp records(%Transducer{name: name}, %Version{} = v) do
    [
      {"scenarios/#{name}.feature", v.scenarios},
      {"scenario-results.tcl", v.scenario_results},
      {"dry-run.tcl", v.dry_run}
    ]
    |> Enum.reject(fn {_, text} -> is_nil(text) end)
    |> Map.new()
  end

  # Drawings (PRD PR-18): the ones the version was accepted with; regenerated only for a version without them.
  defp drawings(_t, %Version{net_svg: net, context_svg: ctx}, _bindings, _specs, _catalog)
       when is_binary(net) and is_binary(ctx),
       do: %{"drawings/net.svg" => net, "drawings/context.svg" => ctx}

  defp drawings(%Transducer{name: name}, %Version{} = v, bindings, specs, catalog) do
    labels = Map.new(bindings, &{&1.transition, "#{&1.api_spec.name} #{&1.operation_id}"})

    points =
      for spec <- specs do
        %{
          name: spec.name,
          base_url: spec.base_url,
          actions: for(b <- bindings, b.api_spec_id == spec.id, do: b.transition)
        }
      end

    symbols = if catalog, do: catalog.drawings, else: %{}

    %{
      "drawings/net.svg" => Actuator.Drawings.net_svg(Versions.net(v), labels),
      "drawings/context.svg" =>
        Actuator.Drawings.context_svg(%{
          transducer: name,
          callers: ["caller"],
          enforcement_points: points,
          symbols: symbols
        })
    }
  end

  @doc "Writes the bundle under `dir`, creating directories and overwriting files."
  @spec write(Version.t(), Path.t(), keyword) :: {:ok, [Path.t()]} | {:error, File.posix()}
  def write(%Version{} = v, dir, opts \\ []) do
    v
    |> bundle(opts)
    |> Enum.reduce_while({:ok, []}, fn {path, contents}, {:ok, written} ->
      full = Path.join(dir, path)

      with :ok <- File.mkdir_p(Path.dirname(full)),
           :ok <- File.write(full, contents) do
        {:cont, {:ok, [path | written]}}
      else
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
    |> case do
      {:ok, written} -> {:ok, Enum.sort(written)}
      error -> error
    end
  end

  @doc """
  Reads a directory or a bundle back. A manifest hash that does not match
  the carried bytes is a diagnostic; a missing manifest or action model is
  an error.
  """
  @spec load(Path.t() | bundle) :: {:ok, loaded} | {:error, String.t()}
  def load(dir) when is_binary(dir) do
    case read_dir(dir) do
      {:ok, bundle} -> load(bundle)
      error -> error
    end
  end

  def load(%{} = bundle) do
    with :ok <- all_binaries(bundle),
         {:ok, manifest} <- fetch(bundle, "manifest.tcl"),
         {:ok, source} <- fetch(bundle, "action-model.cpn.tcl"),
         {:ok, commands} <- tcl_commands(manifest, "manifest.tcl"),
         {:ok, bindings} <- decode_bindings(Map.get(bundle, "bindings.tcl", "")),
         m = Enum.group_by(commands, &hd/1, &tl/1),
         one = fn key -> m |> Map.get(key, [[nil]]) |> hd() |> List.first() end,
         {:ok, transducer} <- required(one.("transducer"), "manifest.tcl: transducer"),
         {:ok, budget} <-
           integer(one.("time_budget_ms") || "60000", "manifest.tcl: time_budget_ms"),
         {:ok, number} <- integer(one.("version") || "1", "manifest.tcl: version"),
         {:ok, corroboration} <-
           integer(one.("corroboration") || "2", "manifest.tcl: corroboration"),
         :ok <- at_least_two(corroboration) do
      secrets =
        Map.new(Map.get(m, "secret", []), fn
          [spec, secret | _] -> {spec, secret}
          _ -> {nil, nil}
        end)

      specs =
        for {"specs/" <> file, src} <- bundle do
          name = Path.rootname(file)
          %{name: name, source: src, secret_name: secrets[name]}
        end
        |> Enum.sort_by(& &1.name)

      modules = for {"data-model/" <> _, src} <- bundle, do: src

      diagnostics =
        hash_diagnostics(m, "spec", fn name -> bundle["specs/#{name}.json"] end) ++
          hash_diagnostics(m, "terms", fn name -> bundle["data-model/#{name}.yang"] end) ++
          hash_diagnostics(m, "drawing", fn name -> bundle["drawings/#{name}.svg"] end) ++
          hash_diagnostics(m, "file", fn name -> bundle[name] end)

      {:ok,
       %{
         transducer: transducer,
         number: number,
         attrs: %{
           source: source,
           entry_place: one.("entry_place"),
           time_budget_ms: budget,
           detection_id_field: dash(one.("detection_id_field")),
           corroboration_n: corroboration,
           statement: dash(one.("statement")),
           author_record: bundle["author.tcl"],
           policies: bundle["policies.cr"],
           rule: bundle["rule.anemos"]
         },
         bindings: bindings,
         specs: specs,
         modules: modules,
         author: one.("author") || "unknown",
         approved_by: dash(one.("approved_by")),
         label: one.("label") || "p-" <> Ecto.UUID.generate(),
         manifest: manifest,
         scenarios: bundle["scenarios/#{transducer}.feature"],
         net_svg: bundle["drawings/net.svg"],
         context_svg: bundle["drawings/context.svg"],
         scenario_results: bundle["scenario-results.tcl"],
         dry_run: bundle["dry-run.tcl"],
         lineage: bundle["lineage.json"],
         diagnostics: diagnostics
       }}
    end
  end

  @doc "SHA-256 of a file's bytes, hex."
  @spec sha256(binary) :: String.t()
  def sha256(bytes), do: :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)

  @doc "A Tcl word: braced when it has whitespace or braces, `{}` when empty."
  @spec word(String.t() | nil) :: String.t()
  def word(nil), do: "-"
  def word(""), do: "{}"

  def word(s) when is_binary(s) do
    cond do
      not String.match?(s, ~r/[\s{}"\;#$\[\]]/) -> s
      balanced?(s) and not String.contains?(s, "\\") -> "{" <> s <> "}"
      true -> String.replace(s, ~r/[\s{}"\;#$\[\]]/, fn c -> "\\" <> c end)
    end
  end

  # Braces may enclose a word only when the braces inside it pair up.
  defp balanced?(s) do
    s
    |> String.graphemes()
    |> Enum.reduce_while(0, fn
      "{", d -> {:cont, d + 1}
      "}", 0 -> {:halt, -1}
      "}", d -> {:cont, d - 1}
      _, d -> {:cont, d}
    end) == 0
  end

  # --- bundle side

  defp manifest(t, v, specs, modules, files, catalog) do
    {path, revision} =
      case catalog do
        %{path: path} when is_binary(path) -> {path, Actuator.Authoring.Catalog.revision(catalog)}
        _ -> stored_catalog_line(v.manifest)
      end

    [
      ["transducer", t.name],
      ["version", Integer.to_string(v.number)],
      ["label", v.label],
      ["author", v.author],
      ["approved_by", v.approved_by],
      ["entry_place", v.entry_place],
      ["time_budget_ms", Integer.to_string(v.time_budget_ms)],
      ["detection_id_field", v.detection_id_field],
      ["corroboration", Integer.to_string(v.corroboration_n || 2)],
      ["statement", v.statement],
      ["catalog", path, revision]
    ]
    |> Kernel.++(for s <- specs, do: ["spec", s.name, sha256(files["specs/#{s.name}.json"])])
    |> Kernel.++(for s <- specs, s.secret_name, do: ["secret", s.name, s.secret_name])
    |> Kernel.++(
      for m <- modules, do: ["terms", m.name, sha256(files["data-model/#{m.name}.yang"])]
    )
    |> Kernel.++(
      for {"drawings/" <> file, svg} <- Enum.sort(files),
          do: ["drawing", Path.rootname(file), sha256(svg)]
    )
    |> Kernel.++(for f <- @authoring_files, files[f], do: ["file", f, sha256(files[f])])
    |> Enum.map_join("", fn words -> Enum.map_join(words, " ", &word/1) <> "\n" end)
  end

  # Without a catalog at hand (the channel client), the version's own manifest says where it came from.
  defp stored_catalog_line(nil), do: {"-", "-"}

  defp stored_catalog_line(manifest) do
    case Regex.run(~r/^catalog (\S+) (\S+)$/m, manifest) do
      [_, path, revision] -> {path, revision}
      _ -> {"-", "-"}
    end
  end

  @doc "The `spec` and `terms` lines of a manifest: what a version was composed from."
  @spec composition(String.t() | nil) :: [String.t()]
  def composition(nil), do: []

  def composition(manifest) do
    manifest
    |> String.split("\n")
    |> Enum.filter(&String.starts_with?(&1, ["spec ", "terms "]))
    |> Enum.sort()
  end

  @doc false
  @spec encode_bindings_rows([map]) :: String.t()
  # The bindings.tcl rows for plain maps (the authoring loop's rows before any Binding exists).
  def encode_bindings_rows(rows) do
    Enum.map_join(rows, "", fn r ->
      slots =
        r.slots |> Enum.sort() |> Enum.map_join(" ", fn {s, f} -> "#{word(s)} #{word(f)}" end)

      Enum.join(
        [
          word(r.transition),
          word(r.spec),
          word(r.operation_id),
          word(r.effect),
          word(r.snapshot_operation_id),
          Integer.to_string(r.timeout_ms),
          "{" <> slots <> "}"
        ],
        " "
      ) <> "\n"
    end)
  end

  defp authoring_files(%Version{author_record: r, policies: p, rule: rule}) do
    for {name, text} <- Enum.zip(@authoring_files, [r, p, rule]),
        is_binary(text),
        into: %{},
        do: {name, text}
  end

  defp encode_bindings(bindings) do
    Enum.map_join(bindings, "", fn %Binding{} = b ->
      slots =
        b
        |> Binding.slots_map()
        |> Enum.sort()
        |> Enum.map_join(" ", fn {s, f} -> "#{word(s)} #{word(f)}" end)

      Enum.join(
        [
          word(b.transition),
          word(b.api_spec.name),
          word(b.operation_id),
          word(b.effect),
          word(b.snapshot_operation_id),
          Integer.to_string(b.timeout_ms),
          "{" <> slots <> "}"
        ],
        " "
      ) <> "\n"
    end)
  end

  # The stored source is the canonical JSON of the document (YAML specs are re-encoded).
  defp spec_source(%ApiSpec{} = spec) do
    case Jason.decode(spec.source) do
      {:ok, _} -> spec.source
      _ -> spec |> ApiSpec.document() |> Jason.encode!(pretty: true)
    end
  end

  defp modules_for(%Version{} = v) do
    imports = Versions.net(v).imports
    Repo.all(from m in YangModule, where: m.name in ^imports, order_by: m.name)
  end

  # --- load side

  defp read_dir(dir) do
    if File.dir?(dir) do
      files =
        dir
        |> Path.join("**")
        |> Path.wildcard(match_dot: false)
        |> Enum.filter(&File.regular?/1)

      {:ok, Map.new(files, &{Path.relative_to(&1, dir), File.read!(&1)})}
    else
      {:error, "#{dir} is not a directory"}
    end
  end

  defp all_binaries(bundle) do
    case Enum.find(bundle, fn {k, v} -> not (is_binary(k) and is_binary(v)) end) do
      nil -> :ok
      {k, _} -> {:error, "#{inspect(k)}: every file is a path and text"}
    end
  end

  defp required(nil, what), do: {:error, "#{what} is missing"}
  defp required(value, _what), do: {:ok, value}

  defp integer(text, what) do
    case Integer.parse(to_string(text)) do
      {n, ""} -> {:ok, n}
      _ -> {:error, "#{what} is not an integer: #{text}"}
    end
  end

  defp fetch(bundle, path) do
    case Map.fetch(bundle, path) do
      {:ok, contents} when is_binary(contents) -> {:ok, contents}
      _ -> {:error, "#{path} is missing"}
    end
  end

  defp tcl_commands(text, path) do
    case ExCpn.Tcl.commands(text) do
      {:ok, commands} -> {:ok, Enum.map(commands, & &1.words)}
      {:error, {line, msg}} -> {:error, "#{path} line #{line}: #{msg}"}
    end
  end

  defp decode_bindings(text) do
    with {:ok, lines} <- tcl_commands(text, "bindings.tcl") do
      Enum.reduce_while(lines, {:ok, []}, fn
        [transition, spec, op, effect, snapshot, timeout, slots], {:ok, acc} ->
          with {:ok, words} when rem(length(words), 2) == 0 <- ExCpn.Tcl.words(slots),
               {:ok, timeout_ms} <- integer(timeout, "bindings.tcl: timeout for #{transition}") do
            b = %{
              transition: transition,
              spec: spec,
              operation_id: op,
              effect: effect,
              snapshot_operation_id: dash(snapshot),
              timeout_ms: timeout_ms,
              slots: words |> Enum.chunk_every(2) |> Map.new(fn [s, f] -> {s, f} end)
            }

            {:cont, {:ok, acc ++ [b]}}
          else
            {:error, msg} when is_binary(msg) -> {:halt, {:error, msg}}
            _ -> {:halt, {:error, "bindings.tcl: slots for #{transition} are not pairs"}}
          end

        words, _ ->
          {:halt,
           {:error,
            "bindings.tcl: expected 7 words, got #{length(words)}: #{Enum.join(words, " ")}"}}
      end)
    end
  end

  defp hash_diagnostics(m, key, lookup) do
    for [name, hash] <- Map.get(m, key, []),
        bytes = lookup.(name),
        is_binary(bytes),
        sha256(bytes) != hash,
        do: "manifest: #{key} #{name} revision differs from carried content"
  end

  defp at_least_two(n) when n >= 2, do: :ok
  defp at_least_two(_), do: {:error, "manifest.tcl: corroboration must be at least 2"}

  defp dash("-"), do: nil
  defp dash(other), do: other

  @doc false
  def upsert_spec(%{name: name, source: source, secret_name: secret}) do
    case Jason.decode(source) do
      {:ok, _} -> ApiSpecs.upsert_content(name, source, secret_name: secret)
      {:error, _} -> {:error, "specs/#{name}.json is not JSON"}
    end
  end

  @doc false
  def upsert_module(source) do
    with {:ok, %{name: name}} <- ExYang.parse(source) do
      case YangModules.get_by_name(name) do
        nil -> YangModules.create_yang_module(%{source: source})
        %YangModule{source: ^source} = m -> {:ok, m}
        m -> YangModules.update_yang_module(m, %{source: source})
      end
    end
  end
end
