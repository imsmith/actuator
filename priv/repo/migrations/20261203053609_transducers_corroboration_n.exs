defmodule Actuator.Repo.Migrations.TransducersCorroborationN do
  use Ecto.Migration

  def change do
    alter table(:transducers) do
      add :corroboration_n, :integer, null: false, default: 2
    end
  end
end
