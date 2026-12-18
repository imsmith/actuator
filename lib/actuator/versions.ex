defmodule Actuator.Versions do
  @moduledoc """
  Transducer versions (PRD PR-14, PR-19). A draft is created by an accepted
  authoring session; it is deployed later, and a transducer row mirrors the
  content of its current version so the admin pages and the listener
  document read one place.
  """

  import Ecto.Query, only: [from: 2]

  alias Actuator.{Journal, Principals, Repo}
  alias Actuator.Jobs.Job
  alias Actuator.Transducers.Transducer
  alias Actuator.Versions.Version

  @doc "Creates the next draft version of a transducer, authored by `author`."
  @spec create_draft(Transducer.t(), map, String.t()) ::
          {:ok, Version.t()} | {:error, Ecto.Changeset.t()}
  def create_draft(%Transducer{id: id} = t, attrs, author) when is_binary(author) do
    attrs = Map.put_new(attrs, :corroboration_n, t.corroboration_n || 2)

    number =
      Map.get(attrs, :number) ||
        (Repo.one(from v in Version, where: v.transducer_id == ^id, select: max(v.number)) || 0) +
          1

    %Version{
      transducer_id: id,
      number: number,
      author: author,
      label: Map.get(attrs, :label) || Map.get(attrs, "label") || "p-" <> Ecto.UUID.generate()
    }
    |> Version.changeset(Map.drop(attrs, [:label, "label", :number]))
    |> Repo.insert()
  end

  @doc "A version by its policy label, or nil."
  @spec by_label(String.t()) :: Version.t() | nil
  def by_label(label) when is_binary(label), do: Repo.get_by(Version, label: label)

  def by_revision(label, number) do
    case Repo.all(from v in Version, where: v.label == ^label and v.number == ^number, limit: 2) do
      [version] -> version
      _ -> nil
    end
  end

  @doc "Fetches by id; raises when missing."
  @spec get!(integer) :: Version.t()
  def get!(id), do: Repo.get!(Version, id)

  @doc "The version a transducer currently runs, or nil before the first deploy."
  @spec current(Transducer.t()) :: Version.t() | nil
  def current(%Transducer{current_version_id: nil}), do: nil
  def current(%Transducer{current_version_id: id}), do: Repo.get(Version, id)

  @doc "A transducer's versions, newest first."
  @spec list(Transducer.t()) :: [Version.t()]
  def list(%Transducer{id: id}),
    do: Repo.all(from v in Version, where: v.transducer_id == ^id, order_by: [desc: v.number])

  @doc "Parses the version's source. Raises if it does not parse; the changeset guarantees it does."
  @spec net(Version.t()) :: ExCpn.Net.t()
  def net(%Version{source: source}) do
    {:ok, net} = ExCpn.parse(source)
    net
  end

  @doc """
  Approves a draft (PRD PR-14): `by` must hold `approve` and must not be the
  version's author. `system` is exempt from the own-version rule, since it
  never authors through a session. Journaled as `version.approved`. The dry
  run and scenario gates arrive with S5.
  """
  @spec approve(Version.t(), String.t()) ::
          {:ok, Version.t()}
          | {:error,
             :not_draft
             | :own_version
             | {:forbidden, String.t()}
             | {:unverified, [String.t()]}
             | {:no_snapshot, String.t()}}
  def approve(%Version{status: "draft"} = v, by) when is_binary(by) do
    cond do
      unverified(v) != [] ->
        {:error, {:unverified, unverified(v)}}

      no_snapshot(v) ->
        {:error, {:no_snapshot, no_snapshot(v)}}

      not Principals.can?(by, "approve") ->
        {:error, {:forbidden, by}}

      by == v.author and by != "system" ->
        {:error, :own_version}

      true ->
        Repo.transaction(fn ->
          v =
            v
            |> Ecto.Changeset.change(
              status: "approved",
              approved_by: by,
              approved_at: DateTime.utc_now()
            )
            |> Repo.update!()

          name = Repo.one(from t in Transducer, where: t.id == ^v.transducer_id, select: t.name)

          Journal.record!(%{
            topic: "version.approved",
            transducer: name,
            data: %{
              "transducer" => name,
              "number" => v.number,
              "label" => v.label,
              "by" => by,
              "author" => v.author
            }
          })

          v
        end)
    end
  end

  def approve(%Version{}, _by), do: {:error, :not_draft}

  # PRD PR-11, PR-14: a recorded, passing dry run and passing scenarios. The
  # legacy paths author as `system` and have no session to record them.
  defp unverified(%Version{author: "system"}), do: []

  defp unverified(%Version{dry_run: dry_run, scenario_results: results}) do
    dry =
      case Actuator.Authoring.DryRun.decode(dry_run) do
        {:ok, %{passed?: true}} -> []
        {:ok, _} -> ["the dry run did not pass"]
        {:error, _} -> ["a dry run and its scenarios are required"]
      end

    dry ++ failed_scenarios(results)
  end

  # Every line must be `scenario NAME passed MESSAGE`; anything else, or no line at all, is unverified.
  defp failed_scenarios(nil), do: ["a dry run and its scenarios are required"]

  defp failed_scenarios(text) do
    case ExCpn.Tcl.commands(text) do
      {:ok, []} ->
        ["a dry run and its scenarios are required"]

      {:ok, commands} ->
        Enum.flat_map(commands, fn
          %{words: ["scenario", _name, "passed", _]} ->
            []

          %{words: ["scenario", name, "failed", message]} ->
            ["scenario #{name} failed: #{message}"]

          %{words: words} ->
            ["scenario results cannot be read: #{Enum.join(words, " ")}"]
        end)

      _ ->
        ["scenario results cannot be read"]
    end
  end

  # PRD PR-14: a snapshot before every change. The authoring path validates it at bind; the runtime path may not.
  defp no_snapshot(%Version{} = v) do
    v
    |> Actuator.Transducers.list_bindings()
    |> Enum.find_value(fn b ->
      if b.effect in ["tighten", "relax"] and is_nil(b.snapshot_operation_id), do: b.transition
    end)
  end

  @doc """
  Makes an approved version the one its transducer runs (PRD PR-19). In one
  transaction: the version becomes `deployed`, the previous deployed version
  becomes `retiring` (or `retired` at once when no job is queued or running
  on it), `current_version_id` and the mirror columns on the transducer are
  updated, and `version.deployed` is journaled. Jobs already accepted keep
  running on their own version.
  """
  @spec deploy(Version.t()) :: {:ok, Version.t()} | {:error, {:status, String.t()}}
  def deploy(%Version{status: "approved"} = v) do
    Journal.serialized(fn ->
      Repo.transaction(fn ->
        t = Repo.get!(Transducer, v.transducer_id)
        previous = current(t)

        v =
          v
          |> Ecto.Changeset.change(status: "deployed", deployed_at: DateTime.utc_now())
          |> Repo.update!()

        t
        |> Ecto.Changeset.change(
          current_version_id: v.id,
          source: v.source,
          entry_place: v.entry_place,
          time_budget_ms: v.time_budget_ms
        )
        |> Repo.update!()

        Journal.record!(%{
          topic: "version.deployed",
          transducer: t.name,
          data: %{
            "transducer" => t.name,
            "number" => v.number,
            "label" => v.label,
            "approved_by" => v.approved_by,
            "previous" => previous && previous.number
          }
        })

        if previous do
          previous |> Ecto.Changeset.change(status: "retiring") |> Repo.update!()
          retire_if_quiescent(previous.id)
        end

        v
      end)
    end)
  end

  def deploy(%Version{status: status}), do: {:error, {:status, status}}

  @doc """
  Retires a `retiring` version once no job is queued or running on it.
  Called after every job closes, with that job's version.
  """
  @spec retire_if_quiescent(integer | nil) :: :retired | :busy | :not_retiring
  def retire_if_quiescent(nil), do: :not_retiring

  def retire_if_quiescent(version_id) do
    Journal.serialized(fn ->
      Repo.transaction(fn ->
        busy? =
          Repo.exists?(
            from j in Job,
              where:
                j.version_id == ^version_id and
                  j.status in ["queued", "running", "pending_approval"]
          )

        case Repo.get(Version, version_id) do
          %Version{status: "retiring"} when busy? ->
            :busy

          %Version{status: "retiring", transducer_id: tid, number: number} ->
            # One conditional update, so two workers closing jobs at once retire it once.
            {count, _} =
              Repo.update_all(
                from(v in Version, where: v.id == ^version_id and v.status == "retiring"),
                set: [status: "retired", retired_at: DateTime.utc_now()]
              )

            if count == 1 do
              name = Repo.one(from t in Transducer, where: t.id == ^tid, select: t.name)

              Journal.record!(%{
                topic: "version.retired",
                transducer: name,
                data: %{"transducer" => name, "number" => number}
              })

              :retired
            else
              :not_retiring
            end

          _ ->
            :not_retiring
        end
      end)
    end)
    |> case do
      {:ok, outcome} -> outcome
      {:error, _} -> :not_retiring
    end
  end

  @doc """
  Rebuilds a version from loaded artifacts (`Actuator.Artifacts.load/1`):
  the transducer is found or created by name, specs and modules are
  upserted, the draft is created with the carried label and manifest, and
  the bindings are bound. `opts[:approved_by]` marks it approved by that
  name, as a deploy over the channel does. All or nothing.
  """
  @spec import(Actuator.Artifacts.loaded(), keyword) ::
          {:ok, Version.t()} | {:error, Ecto.Changeset.t() | String.t()}
  def import(loaded, opts) do
    Repo.transaction(fn ->
      with nil <- by_label(loaded.label),
           {:ok, _} <- each(loaded.modules, &Actuator.Artifacts.upsert_module/1),
           {:ok, specs} <- each(loaded.specs, &Actuator.Artifacts.upsert_spec/1),
           {:ok, t} <- transducer_for(loaded.transducer, loaded.attrs),
           attrs =
             loaded.attrs
             |> Map.put(:label, loaded.label)
             |> Map.put(:manifest, loaded.manifest)
             |> Map.put(:number, loaded.number)
             |> Map.put(:scenarios, loaded[:scenarios])
             |> Map.put(:scenario_results, loaded[:scenario_results])
             |> Map.put(:dry_run, loaded[:dry_run])
             |> Map.put(:net_svg, loaded[:net_svg])
             |> Map.put(:context_svg, loaded[:context_svg]),
           {:ok, v} <- create_draft(t, attrs, loaded.author),
           {:ok, _} <- bind_loaded(v, loaded.bindings, Map.new(specs, &{&1.name, &1})),
           {:ok, v} <- mark_approved(v, opts[:approved_by]) do
        v
      else
        # The same artifacts again (a retried deploy): the version they already made.
        %Version{} = existing -> existing
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp each(items, fun) do
    Enum.reduce_while(items, {:ok, []}, fn item, {:ok, acc} ->
      case fun.(item) do
        {:ok, result} -> {:cont, {:ok, acc ++ [result]}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp transducer_for(name, attrs) do
    case Repo.get_by(Transducer, name: name) do
      nil -> %Transducer{} |> Transducer.changeset(Map.put(attrs, :name, name)) |> Repo.insert()
      t -> {:ok, t}
    end
  end

  defp bind_loaded(v, bindings, specs) do
    each(bindings, fn b ->
      case specs[b.spec] do
        nil ->
          {:error, "binding #{b.transition}: spec #{b.spec} is not in the bundle"}

        spec ->
          Actuator.Transducers.bind(v, b.transition, spec, b.operation_id, b.slots,
            effect: b.effect,
            snapshot: b.snapshot_operation_id,
            timeout_ms: b.timeout_ms
          )
      end
    end)
  end

  defp mark_approved(v, nil), do: {:ok, v}

  defp mark_approved(v, by) do
    v
    |> Ecto.Changeset.change(status: "approved", approved_by: by, approved_at: DateTime.utc_now())
    |> Repo.update()
  end
end
