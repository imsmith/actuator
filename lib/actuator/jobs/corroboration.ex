defmodule Actuator.Jobs.Corroboration do
  @moduledoc "One caller's agreeing signal for a run paused at a relax (PRD PR-08). One row per caller per job."

  use Ecto.Schema

  @type t :: %__MODULE__{}

  schema "corroborations" do
    belongs_to :job, Actuator.Jobs.Job
    field :caller, :string

    timestamps(type: :utc_datetime_usec, updated_at: false)
  end
end
