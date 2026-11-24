defmodule Actuator.Repo.Migrations.CreateJobs do
  use Ecto.Migration

  def change do
    create table(:jobs) do
      add :transducer_id, references(:transducers, on_delete: :delete_all), null: false
      add :transducer, :string, null: false
      add :status, :string, null: false, default: "queued"
      add :token, :map, null: false
      add :code, :integer
      add :result, :map
      add :started_at, :utc_datetime
      add :finished_at, :utc_datetime

      timestamps(type: :utc_datetime)
    end

    create index(:jobs, [:status, :id])
    create index(:jobs, [:transducer_id, :id])
  end
end
