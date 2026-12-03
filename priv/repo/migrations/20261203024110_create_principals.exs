defmodule Actuator.Repo.Migrations.CreatePrincipals do
  use Ecto.Migration

  def up do
    create table(:principals) do
      add :name, :string, null: false
      add :capabilities, :string, null: false, default: ""

      timestamps(type: :utc_datetime)
    end

    create unique_index(:principals, [:name])

    execute """
    INSERT INTO principals (name, capabilities, inserted_at, updated_at)
    VALUES ('system', 'author approve approve_relax restore', CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
    """
  end

  def down do
    drop table(:principals)
  end
end
