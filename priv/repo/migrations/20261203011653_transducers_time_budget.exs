defmodule Actuator.Repo.Migrations.TransducersTimeBudget do
  use Ecto.Migration

  def change do
    alter table(:transducers) do
      add :time_budget_ms, :integer, null: false, default: 60_000
    end
  end
end
