defmodule Actuator.Repo.Migrations.CreateCorroborations do
  use Ecto.Migration

  def change do
    create table(:corroborations) do
      add :job_id, references(:jobs, on_delete: :delete_all), null: false
      add :caller, :string, null: false

      timestamps(type: :utc_datetime_usec, updated_at: false)
    end

    create unique_index(:corroborations, [:job_id, :caller])
  end
end
