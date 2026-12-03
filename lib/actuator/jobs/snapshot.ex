defmodule Actuator.Jobs.Snapshot do
  @moduledoc """
  The before-state of one action in one job (PRD PR-04): what the snapshot
  operation read immediately before the change was sent, with everything
  reversal needs to set it back: the spec, the operation that made the
  change, its slot bindings, the token that filled them, and the timeout.
  """
  use Ecto.Schema
  import Ecto.Changeset
  import Ecto.Query, only: [from: 2]

  alias Actuator.Repo

  @type t :: %__MODULE__{}

  schema "snapshots" do
    field :transition, :string
    field :operation_id, :string
    field :slots, :string
    field :timeout_ms, :integer, default: 10_000
    field :token, :map
    field :before, :map
    field :restored_at, :utc_datetime
    field :restore_error, :string
    field :refused, :boolean, default: false
    belongs_to :job, Actuator.Jobs.Job
    belongs_to :api_spec, Actuator.ApiSpecs.ApiSpec
    timestamps(type: :utc_datetime)
  end

  @fields ~w(job_id transition api_spec_id operation_id slots timeout_ms token before)a

  @doc "Records a before-state. Called by the enforcement edge before it sends the change."
  @spec record(map) :: {:ok, t} | {:error, Ecto.Changeset.t()}
  def record(attrs) do
    %__MODULE__{}
    |> cast(attrs, @fields)
    |> validate_required([:job_id, :transition, :api_spec_id, :operation_id, :token, :before])
    |> Repo.insert()
  end

  @doc "Marks a snapshot whose change was refused with a 4xx: never in effect, kept for the record, not set back."
  @spec refuse(t) :: t
  def refuse(%__MODULE__{} = s), do: s |> change(refused: true) |> Repo.update!()

  @doc "All of a job's snapshots, refused ones included, newest first."
  @spec all_for_job(integer) :: [t]
  def all_for_job(job_id) do
    Repo.all(
      from s in __MODULE__, where: s.job_id == ^job_id, order_by: [desc: s.id], preload: :api_spec
    )
  end

  @doc "A job's snapshots that may be in effect, newest first: the order reversal walks them."
  @spec for_job(integer) :: [t]
  def for_job(job_id) do
    Repo.all(
      from s in __MODULE__,
        where: s.job_id == ^job_id and not s.refused,
        order_by: [desc: s.id],
        preload: :api_spec
    )
  end

  @doc "Marks a snapshot restored, or records why it could not be."
  @spec mark(t, :restored | {:error, String.t()}) :: t
  def mark(%__MODULE__{} = s, :restored),
    do: s |> change(restored_at: DateTime.utc_now(:second)) |> Repo.update!()

  def mark(%__MODULE__{} = s, {:error, why}),
    do: s |> change(restore_error: why) |> Repo.update!()
end
