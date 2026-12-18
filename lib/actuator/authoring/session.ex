defmodule Actuator.Authoring.Session do
  @moduledoc """
  One evaluation of a policy document against a catalog (PRD PR-01): the
  whole projection, re-derived on every edit. Pure, no process, no
  database, no network. `accept/3` is the one function that writes.
  """

  alias Actuator.{ApiSpecs, Repo, Transducers, YangModules}
  alias Actuator.Authoring.{Catalog, Derive, Document, Simulate}
  alias Actuator.Authoring.Document.Action
  alias Actuator.Authoring.Template

  defmodule Projection do
    @moduledoc "Everything the authoring page shows for one document."
    defstruct document: nil,
              markdown: nil,
              statement: "",
              terms: %{},
              yang_source: "",
              net: nil,
              net_source: "",
              templates: [],
              sample: %{},
              simulation: nil,
              scenarios: [],
              dry_run: nil,
              context_map: "",
              diagnostics: [],
              elapsed_ms: 0

    @type t :: %__MODULE__{
            document: Document.t(),
            markdown: String.t() | nil,
            statement: String.t(),
            terms: %{String.t() => String.t()},
            yang_source: String.t(),
            net: ExCpn.Net.t() | nil,
            net_source: String.t(),
            templates: [Derive.resolved()],
            sample: map(),
            simulation: Simulate.result() | nil,
            scenarios: [Actuator.Scenarios.Runner.result()],
            dry_run: Actuator.Authoring.DryRun.t() | nil,
            context_map: String.t(),
            diagnostics: [String.t()],
            elapsed_ms: non_neg_integer
          }
  end

  @doc "Evaluates the document. Never raises; a net that does not parse leaves `net` and `simulation` nil."
  @spec evaluate(String.t(), Catalog.t()) :: Projection.t()
  def evaluate(markdown, %Catalog{} = catalog) do
    {micros, projection} = :timer.tc(fn -> project(markdown, catalog) end)
    %{projection | elapsed_ms: div(micros, 1000)}
  end

  defp project(markdown, catalog) do
    doc = Document.parse(markdown)
    resolved = Derive.resolve_actions(doc, catalog)
    terms = Derive.terms(doc, catalog)
    net_source = Derive.net(doc, resolved)
    sample = Derive.sample(doc, terms)

    {net, simulation, problems} =
      case ExCpn.parse(net_source) do
        {:ok, net} ->
          case check_net(doc, net, resolved) do
            [] -> {net, Simulate.run(net, resolved, sample), []}
            errors -> {nil, nil, errors}
          end

        {:error, _} ->
          {nil, nil, []}
      end

    projection = %Projection{
      document: doc,
      markdown: markdown,
      statement: Derive.statement(doc, resolved),
      terms: terms,
      yang_source: Derive.yang(doc, terms),
      net: net,
      net_source: net_source,
      templates: resolved,
      sample: sample,
      simulation: simulation,
      diagnostics:
        Enum.map(doc.problems, fn {l, m} -> "line #{l}: #{m}" end) ++
          Derive.diagnostics(doc, catalog, resolved) ++ problems
    }

    finish(projection, catalog)
  end

  defp check_net(%{cpn: nil}, _, _), do: []

  defp check_net(doc, net, resolved) do
    expected = Enum.sort(Enum.map(resolved, fn {a, _, _, _} -> a.name end))

    cond do
      ExCpn.validate(net) |> elem(0) != :ok ->
        ["Invalid action net."]

      net.imports != [Derive.module_name(doc)] || !ExCpn.Net.place(net, "inbox") ->
        ["Keep the policy module and the inbox place."]

      Enum.sort(Enum.map(net.transitions, & &1.name)) != expected ->
        ["Keep one transition for each policy action."]

      true ->
        []
    end
  end

  @doc false
  @spec finish(Projection.t(), Catalog.t()) :: Projection.t()
  # The tail every front end shares: the context map, the dry run and the
  # scenarios (PRD PR-11, PR-16, PR-18) from a projection whose document,
  # net, templates and sample are filled. Pure, re-derived on every edit.
  def finish(
        %Projection{document: doc, templates: resolved, net: net} = projection,
        %Catalog{} = catalog
      ) do
    projection = %{
      projection
      | context_map: Actuator.Drawings.context_svg(context(doc, resolved, catalog))
    }

    case net do
      nil ->
        projection

      _ ->
        %{
          projection
          | dry_run: Actuator.Authoring.DryRun.record(projection),
            scenarios:
              doc
              |> Derive.scenarios(catalog)
              |> Enum.map(&Actuator.Scenarios.Runner.run(&1, projection))
        }
    end
  end

  # The context map's content (PRD PR-18): one enforcement point per spec the actions use.
  defp context(doc, resolved, %Catalog{} = catalog) do
    points =
      resolved
      |> Enum.flat_map(fn
        {%Action{name: n}, %Template{spec: spec}, _, _} -> [{spec, n}]
        _ -> []
      end)
      |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
      |> Enum.sort()
      |> Enum.map(fn {spec, actions} ->
        %{
          name: spec,
          base_url: get_in(catalog.specs, [spec, "servers", Access.at(0), "url"]),
          actions: actions
        }
      end)

    %{
      transducer: doc.name || "transducer",
      callers: ["caller"],
      enforcement_points: points,
      symbols: catalog.drawings
    }
  end

  @doc """
  Writes an accepted projection as a draft version (PRD PR-14): the YANG
  module, any catalog spec the document fires (refreshed from the catalog
  when stored with other content, keeping a stored base_url), the
  transducer if it is new, the draft, and one slot-bound binding per
  action. Nothing is deployed. Refused with the diagnostics when there are
  any, and when a data model of the same name exists with different
  content. All or nothing. `opts`: `:author` (required, a principal name),
  `:artifacts_dir` (the version's files are written there, PR-17; the
  manifest is stored on the version either way), `:extra` (columns a front end
  adds to the draft: `author_record`, `policies`, `rule` from `/author`).
  """
  @spec accept(Projection.t(), String.t(), Catalog.t(), keyword) ::
          {:ok, Actuator.Versions.Version.t()} | {:error, Ecto.Changeset.t() | [String.t()]}
  def accept(projection, name, catalog, opts \\ [])

  def accept(%Projection{diagnostics: [_ | _] = diagnostics}, _name, _catalog, _opts),
    do: {:error, diagnostics}

  def accept(%Projection{} = p, name, %Catalog{} = catalog, opts) do
    author = Keyword.fetch!(opts, :author)

    p = if opts[:revision], do: isolate_model(p, catalog), else: p

    case verification(p) do
      [] -> do_accept(p, name, catalog, author, opts)
      reasons -> {:error, reasons}
    end
  end

  # Published YANG modules are shared by running jobs. Give changed schemas a
  # stable internal name, keeping the editor heading and HTTP route untouched.
  defp isolate_model(p, catalog) do
    name = Derive.module_name(p.document)

    case YangModules.get_by_name(name) do
      %{source: old} when old != p.yang_source ->
        digest =
          :crypto.hash(:sha256, p.yang_source)
          |> Base.encode16(case: :lower)
          |> binary_part(0, 12)

        internal = name <> "-" <> digest
        doc = %{p.document | name: internal}

        source =
          Regex.replace(
            ~r/(^\s*yang\s+import\s+|-type\s+)#{Regex.escape(name)}(?=\s|:|$)/m,
            p.net_source,
            fn _, prefix -> prefix <> internal end
          )

        {:ok, net} = ExCpn.parse(source)

        finish(
          %{
            p
            | net_source: source,
              net: net,
              yang_source:
                if(p.markdown,
                  do: Derive.yang(doc, p.terms),
                  else:
                    Regex.replace(
                      ~r/^(\s*module\s+)#{Regex.escape(name)}(?=\s*\{)/m,
                      p.yang_source,
                      fn _, prefix -> prefix <> internal end
                    )
                )
          },
          catalog
        )

      _ ->
        p
    end
  end

  # PRD PR-11: no acceptance without a passing dry run and passing scenarios.
  defp verification(%Projection{dry_run: dry_run, scenarios: scenarios}) do
    dry =
      case dry_run do
        %{passed?: true} -> []
        %{reasons: reasons} -> ["a dry run and its scenarios are required" | reasons]
        nil -> ["a dry run and its scenarios are required"]
      end

    failed =
      for %{status: :failed, name: n, failed_step: step, message: m} <- scenarios do
        "scenario #{n} failed at: #{(step && step.text) || "?"} (#{m})"
      end

    none =
      if scenarios == [] and dry == [],
        do: [
          "a dry run and its scenarios are required",
          "no scenarios: add a scenario block or list catalog features"
        ],
        else: []

    dry ++ none ++ failed
  end

  defp do_accept(%Projection{} = p, name, %Catalog{} = catalog, author, opts) do
    content = %{source: p.net_source, entry_place: "inbox"}

    # The chain lock before the transaction, as every other journaling write does.
    Actuator.Journal.serialized(fn ->
      accept_transaction(p, name, catalog, author, opts, content)
    end)
  end

  defp accept_transaction(p, name, catalog, author, opts, content) do
    Repo.transaction(fn ->
      with {:ok, _module} <- upsert_module(p.yang_source),
           {:ok, specs} <- ensure_specs(p.templates, catalog),
           {:ok, transducer} <- transducer_for(name, content),
           {:ok, version} <-
             Actuator.Versions.create_draft(
               transducer,
               Map.merge(records(p, name, transducer, catalog), Map.new(opts[:extra] || %{})),
               author
             ),
           :ok <- bind_all(version, p.templates, specs),
           {:ok, version} <- store_manifest(version, catalog),
           :ok <- journal_accepted(p, name, version, catalog),
           :ok <- write_artifacts(version, opts[:artifacts_dir], catalog) do
        version
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  # The accepted records (PRD PR-11): the dry run, the scenarios as one feature, and their results.
  defp records(%Projection{} = p, name, transducer, catalog) do
    number = length(Actuator.Versions.list(transducer)) + 1
    scenarios = Enum.map(p.scenarios, & &1.name)

    labels =
      for {action, %{} = template, _, _} <- p.templates,
          into: %{},
          do: {action.name, "#{template.spec} #{template.operation}"}

    %{
      source: p.net_source,
      entry_place: "inbox",
      detection_id_field: detection_id_field(p.document),
      statement: p.statement,
      workbench_source: p.markdown,
      net_svg: Actuator.Drawings.net_svg(p.net, labels),
      context_svg: p.context_map,
      dry_run: Actuator.Authoring.DryRun.encode(p.dry_run),
      scenarios:
        Actuator.Scenarios.Gherkin.encode(
          "#{name} version #{number}",
          p.document
          |> Actuator.Authoring.Derive.scenarios(catalog)
          |> Enum.filter(&(&1.name in scenarios))
        ),
      scenario_results:
        Enum.map_join(p.scenarios, "", fn r ->
          "scenario #{Actuator.Artifacts.word(r.name)} #{r.status} #{Actuator.Artifacts.word(r.message || "")}\n"
        end)
    }
  end

  # The trigger field whose term is `detection-id` (decision S6-2), if any.
  defp detection_id_field(%Document{trigger: trigger}) do
    Enum.find_value(trigger || [], fn {field, term} -> term == "detection-id" && field end)
  end

  # A new transducer row carries the draft's content and has no current
  # version until a deploy, so the listener does not know it yet; an existing
  # one is left as it is.
  defp transducer_for(name, content) do
    case Transducers.get_by_name(name) do
      nil ->
        %Transducers.Transducer{}
        |> Transducers.Transducer.changeset(Map.put(content, :name, name))
        |> Repo.insert()

      transducer ->
        {:ok, transducer}
    end
  end

  # Lineage (PRD PR-20): what was accepted, from what, with what evidence.
  defp journal_accepted(%Projection{} = p, name, version, catalog) do
    Actuator.Journal.record!(%{
      topic: "version.accepted",
      transducer: name,
      data: %{
        "transducer" => name,
        "number" => version.number,
        "label" => version.label,
        "statement" => version.statement,
        "author" => version.author,
        "catalog" => [catalog.path, Catalog.revision(catalog)],
        "composition" => Actuator.Artifacts.composition(version.manifest),
        "dry_run_passed" => p.dry_run && p.dry_run.passed?,
        "scenarios" =>
          Enum.map(p.scenarios, &%{"name" => &1.name, "status" => to_string(&1.status)})
      }
    })

    :ok
  rescue
    e in Actuator.Journal.WriteError -> {:error, ["journal: #{Exception.message(e)}"]}
  end

  defp store_manifest(version, catalog) do
    manifest = Actuator.Artifacts.bundle(version, catalog: catalog)["manifest.tcl"]
    version |> Ecto.Changeset.change(manifest: manifest) |> Repo.update()
  end

  defp write_artifacts(_version, nil, _catalog), do: :ok

  defp write_artifacts(version, dir, catalog) do
    case Actuator.Artifacts.write(version, dir, catalog: catalog) do
      {:ok, _} ->
        {:ok, :written}

      {:error, posix} ->
        {:error, ["artifacts: cannot write #{dir}: #{:file.format_error(posix)}"]}
    end
    |> case do
      {:ok, _} -> :ok
      error -> error
    end
  end

  defp upsert_module(source) do
    {:ok, %{name: name}} = ExYang.parse(source)

    case YangModules.get_by_name(name) do
      nil -> YangModules.create_yang_module(%{source: source})
      %{source: ^source} = existing -> {:ok, existing}
      _ -> {:error, ["data model #{name} already exists with different content"]}
    end
  end

  defp ensure_specs(templates, catalog) do
    templates
    |> Enum.flat_map(fn
      {_, %Template{spec: spec}, _, _} -> [spec]
      _ -> []
    end)
    |> Enum.uniq()
    |> Enum.reduce_while({:ok, %{}}, fn spec_name, {:ok, acc} ->
      case store_spec(spec_name, catalog) do
        {:ok, spec} -> {:cont, {:ok, Map.put(acc, spec_name, spec)}}
        {:error, changeset} -> {:halt, {:error, changeset}}
      end
    end)
  end

  # The catalog is the source of truth for a name; a spec a version already
  # binds to is superseded, never changed under it (ApiSpecs.upsert_content/3).
  defp store_spec(spec_name, catalog) do
    document = Map.fetch!(catalog.specs, spec_name)
    ApiSpecs.upsert_content(spec_name, Jason.encode!(document))
  end

  defp bind_all(version, templates, specs) do
    Enum.reduce_while(templates, :ok, fn
      {%Action{name: t} = a, %Template{spec: spec, operation: op}, bindings, _}, :ok ->
        opts = [effect: a.effect, snapshot: a.snapshot]

        case Transducers.bind(version, t, specs[spec], op, bindings, opts) do
          {:ok, _} -> {:cont, :ok}
          {:error, changeset} -> {:halt, {:error, changeset}}
        end

      _, :ok ->
        {:cont, :ok}
    end)
  end
end
