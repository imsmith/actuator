defmodule Actuator.Repo.Migrations.VersionsDryRunScenarios do
  use Ecto.Migration

  def change do
    alter table(:transducer_versions) do
      add :dry_run, :text
      add :scenarios, :text
      add :scenario_results, :text
    end
  end
end
