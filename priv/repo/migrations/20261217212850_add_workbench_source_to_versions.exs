defmodule Actuator.Repo.Migrations.AddWorkbenchSourceToVersions do
  use Ecto.Migration

  def change do
    alter table(:transducer_versions) do
      add :workbench_source, :text
    end
  end
end
