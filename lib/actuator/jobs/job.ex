defmodule Actuator.Jobs.Job do
  @moduledoc """
  One request to a transducer, from `queued` through `running` to `contained`
  or `failed`. `code` is the HTTP status the final response carries and
  `result` its body: the final marking on success, the downstream response or
  error otherwise.
  """

  use Ecto.Schema

  @type t :: %__MODULE__{}

  @statuses ~w(queued running pending_approval contained reversed failed rejected restored)

  schema "jobs" do
    belongs_to :transducer_ref, Actuator.Transducers.Transducer, foreign_key: :transducer_id
    belongs_to :version, Actuator.Versions.Version
    field :transducer, :string
    field :status, :string, default: "queued"
    field :token, :map
    field :code, :integer
    field :result, :map
    field :started_at, :utc_datetime
    field :finished_at, :utc_datetime
    field :confirmed_at, :utc_datetime_usec
    field :caller, :string
    field :detection_id, :string
    field :relax_approved_by, :string
    field :relax_approved_at, :utc_datetime_usec
    field :restored_by, :string
    field :pending_transition, :string

    timestamps(type: :utc_datetime)
  end

  @doc "The lifecycle, in order."
  @spec statuses() :: [String.t()]
  def statuses, do: @statuses

  @doc "The public view of a job, as the listener API returns it."
  @spec view(t) :: map
  def view(%__MODULE__{} = job) do
    %{
      id: job.id,
      transducer: job.transducer,
      version: version_number(job),
      caller: job.caller,
      detection_id: job.detection_id,
      status: job.status,
      code: job.code,
      token: job.token,
      result: job.result,
      queued_at: job.inserted_at,
      started_at: job.started_at,
      finished_at: job.finished_at,
      confirmed_at: job.confirmed_at,
      relax_approved_by: job.relax_approved_by,
      restored_by: job.restored_by,
      pending_transition: job.pending_transition,
      corroborations: Actuator.Jobs.corroborations(job)
    }
  end

  defp version_number(%__MODULE__{version: %{number: n}}), do: n
  defp version_number(_), do: nil
end
