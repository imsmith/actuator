defmodule Actuator.Repo.Migrations.CreateTransducerVersions do
  use Ecto.Migration

  def up do
    create table(:transducer_versions) do
      add :transducer_id, references(:transducers, on_delete: :delete_all), null: false
      add :number, :integer, null: false
      add :status, :string, null: false, default: "draft"
      add :source, :text, null: false
      add :entry_place, :string, null: false
      add :time_budget_ms, :integer, null: false, default: 60_000
      add :label, :string, null: false
      add :author, :string, null: false
      add :approved_by, :string
      add :approved_at, :utc_datetime_usec
      add :deployed_at, :utc_datetime_usec
      add :retired_at, :utc_datetime_usec
      add :manifest, :text

      timestamps(type: :utc_datetime)
    end

    create unique_index(:transducer_versions, [:transducer_id, :number])
    create index(:transducer_versions, [:status])

    alter table(:bindings) do
      add :version_id, references(:transducer_versions, on_delete: :delete_all)
    end

    alter table(:jobs) do
      add :version_id, references(:transducer_versions, on_delete: :nilify_all)
    end

    alter table(:transducers) do
      add :current_version_id, :integer
    end

    drop unique_index(:bindings, [:transducer_id, :transition])
    create unique_index(:bindings, [:version_id, :transition])
    create index(:jobs, [:version_id, :status])

    # Every existing transducer becomes version 1, deployed, by the system.
    execute """
    INSERT INTO transducer_versions
      (transducer_id, number, status, source, entry_place, time_budget_ms, label, author,
       approved_by, approved_at, deployed_at, inserted_at, updated_at)
    SELECT id, 1, 'deployed', source, entry_place, time_budget_ms,
           'p-' || lower(hex(randomblob(16))), 'system', 'system',
           CURRENT_TIMESTAMP, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
    FROM transducers
    """

    execute """
    UPDATE transducers SET current_version_id =
      (SELECT v.id FROM transducer_versions v WHERE v.transducer_id = transducers.id)
    """

    execute """
    UPDATE bindings SET version_id =
      (SELECT current_version_id FROM transducers t WHERE t.id = bindings.transducer_id)
    """

    execute """
    UPDATE jobs SET version_id =
      (SELECT current_version_id FROM transducers t WHERE t.id = jobs.transducer_id)
    """
  end

  def down do
    drop index(:bindings, [:version_id, :transition])
    create unique_index(:bindings, [:transducer_id, :transition])

    alter table(:transducers), do: remove(:current_version_id)
    alter table(:jobs), do: remove(:version_id)
    alter table(:bindings), do: remove(:version_id)
    drop table(:transducer_versions)
  end
end
