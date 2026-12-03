defmodule Actuator.Repo.Migrations.TransducersDedupeWindow do
  use Ecto.Migration

  def change do
    alter table(:transducers) do
      add :dedupe_window_s, :integer, null: false, default: 3600
    end
  end
end
