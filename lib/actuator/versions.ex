defmodule Actuator.Versions do
  @moduledoc """
  Transducer versions (PRD PR-14, PR-19). A draft is created by an accepted
  authoring session; it is deployed later, and a transducer row mirrors the
  content of its current version so the admin pages and the listener
  document read one place.
  """

  import Ecto.Query, only: [from: 2]

  alias Actuator.Repo
  alias Actuator.Transducers.Transducer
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
  Makes a version the one its transducer runs: sets `current_version_id`
  and mirrors the content onto the transducer row. The version is marked
  `deployed`. Approval and retirement of the previous version arrive with
  the next tasks.
  """
  @spec deploy(Version.t()) :: {:ok, Version.t()}
  def deploy(%Version{} = v) do
    Repo.transaction(fn ->
      v =
        v
        |> Ecto.Changeset.change(status: "deployed", deployed_at: DateTime.utc_now())
        |> Repo.update!()

      Repo.get!(Transducer, v.transducer_id)
      |> Ecto.Changeset.change(
        current_version_id: v.id,
        source: v.source,
        entry_place: v.entry_place,
        time_budget_ms: v.time_budget_ms
      )
      |> Repo.update!()

      v
    end)
  end
end
