defmodule Actuator.Jobs.Corroboration do
  @moduledoc """
  One signal for the relax transition a run is paused at (PRD PR-08): a
  caller's corroboration (`kind` "corroboration", `name` the caller) or a
  principal's approval (`kind` "approval", `name` the principal). One row
  per name per kind per transition per job.
  """

  use Ecto.Schema

  @type t :: %__MODULE__{}

  schema "corroborations" do
    belongs_to :job, Actuator.Jobs.Job
    field :transition, :string
    field :kind, :string, default: "corroboration"
    field :name, :string

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
