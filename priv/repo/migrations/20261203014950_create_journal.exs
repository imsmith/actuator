defmodule Actuator.Repo.Migrations.CreateJournal do
  use Ecto.Migration

  def change do
    create table(:journal) do
      add :job_id, references(:jobs, on_delete: :nilify_all)
      add :transducer, :string
      add :topic, :string, null: false
      add :event, :map, null: false
      add :prev, :string
      add :address, :string, null: false
      add :recorded_at, :utc_datetime_usec, null: false
    end

    create unique_index(:journal, [:address])
    # One chain: only one entry may follow any given entry, and only one genesis.
    create unique_index(:journal, [:prev])
    create index(:journal, [:job_id])
    create index(:journal, [:recorded_at])
  end
end
