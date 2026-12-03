defmodule Actuator.Repo.Migrations.SnapshotsRefused do
  use Ecto.Migration

  def change do
    alter table(:snapshots) do
      # The change was refused with a 4xx: never in effect, kept for the record, not set back.
      add :refused, :boolean, null: false, default: false
    end
  end
end
