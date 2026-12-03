defmodule Actuator.Repo.Migrations.BindingsEffectSnapshotTimeout do
  use Ecto.Migration

  def change do
    alter table(:bindings) do
      add :effect, :string, null: false, default: "observe"
      add :snapshot_operation_id, :string
      add :timeout_ms, :integer, null: false, default: 10_000
    end
  end
end
