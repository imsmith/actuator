defmodule Actuator.Repo.Migrations.GateSignals do
  use Ecto.Migration

  # Corroborations and approvals are signals for one relax transition of a run (review: Important 2, 8).
  def change do
    drop unique_index(:corroborations, [:job_id, :caller])
    rename table(:corroborations), :caller, to: :name

    alter table(:corroborations) do
      add :transition, :string, null: false, default: ""
      add :kind, :string, null: false, default: "corroboration"
    end

    create unique_index(:corroborations, [:job_id, :transition, :kind, :name])

    alter table(:jobs) do
      add :pending_transition, :string
    end

    alter table(:transducer_versions) do
      add :corroboration_n, :integer, null: false, default: 2
    end
  end
end
