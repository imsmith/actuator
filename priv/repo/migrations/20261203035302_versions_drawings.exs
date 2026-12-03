defmodule Actuator.Repo.Migrations.VersionsDrawings do
  use Ecto.Migration

  def change do
    alter table(:transducer_versions) do
      add :net_svg, :text
      add :context_svg, :text
    end
  end
end
