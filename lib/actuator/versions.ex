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
  alias Actuator.Transducers.{Telemetry, Transducer}
  alias Actuator.Versions.Version

  @doc "Creates the next draft version of a transducer, authored by `author`."
  @spec create_draft(Transducer.t(), map, String.t()) ::
          {:ok, Version.t()} | {:error, Ecto.Changeset.t()}
  def create_draft(%Transducer{id: id}, attrs, author) when is_binary(author) do
    number =
      (Repo.one(from v in Version, where: v.transducer_id == ^id, select: max(v.number)) || 0) + 1

    %Version{
      transducer_id: id,
      number: number,
      author: author,
      label: Map.get(attrs, :label) || Map.get(attrs, "label") || "p-" <> Ecto.UUID.generate()
    }
    |> Version.changeset(Map.drop(attrs, [:label, "label"]))
    |> Repo.insert()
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
          {:ok, Version.t()} | {:error, :not_draft | :own_version | {:forbidden, String.t()}}
  def approve(%Version{status: "draft"} = v, by) when is_binary(by) do
    cond do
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
            data: %{"transducer" => name, "number" => v.number, "by" => by, "author" => v.author}
          })

          v
        end)
    end
  end

  def approve(%Version{}, _by), do: {:error, :not_draft}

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

        Telemetry.deployed(%{transducer: t.name})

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
    busy? =
      Repo.exists?(
        from j in Job, where: j.version_id == ^version_id and j.status in ["queued", "running"]
      )

    case Repo.get(Version, version_id) do
      %Version{status: "retiring"} when busy? ->
        :busy

      %Version{status: "retiring", transducer_id: tid} = v ->
        v
        |> Ecto.Changeset.change(status: "retired", retired_at: DateTime.utc_now())
        |> Repo.update!()

        name = Repo.one(from t in Transducer, where: t.id == ^tid, select: t.name)

        Journal.record!(%{
          topic: "version.retired",
          transducer: name,
          data: %{"transducer" => name, "number" => v.number}
        })

        :retired

      _ ->
        :not_retiring
    end
  end
end
