defmodule Actuator.Repo.Migrations.CreateCallers do
  use Ecto.Migration

  def change do
    create table(:callers) do
      add :transducer_id, references(:transducers, on_delete: :delete_all), null: false
      add :name, :string, null: false
      add :token_hash, :string, null: false
      add :revoked_at, :utc_datetime_usec

      timestamps(type: :utc_datetime)
    end

    create unique_index(:callers, [:transducer_id, :name])
    create unique_index(:callers, [:token_hash])

    alter table(:jobs) do
      add :caller, :string
      add :detection_id, :string
    end

    create index(:jobs, [:transducer_id, :detection_id])
  end
end
