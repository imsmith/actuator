defmodule Actuator.Repo.Migrations.VersionsStatement do
  use Ecto.Migration

  def change do
    alter table(:transducer_versions) do
      add :detection_id_field, :string
      add :statement, :text
    end
  end
end
