defmodule Actuator.Repo.Migrations.CreateSnapshots do
  use Ecto.Migration

  def change do
    create table(:snapshots) do
      add :job_id, references(:jobs, on_delete: :delete_all), null: false
      add :transition, :string, null: false
      add :api_spec_id, references(:api_specs, on_delete: :nilify_all)
      add :operation_id, :string, null: false
      add :slots, :text
      add :timeout_ms, :integer, null: false, default: 10_000
      add :token, :map, null: false
      add :before, :map, null: false
      add :restored_at, :utc_datetime
      add :restore_error, :text
      timestamps(type: :utc_datetime)
    end

    create index(:snapshots, [:job_id])
  end
end
