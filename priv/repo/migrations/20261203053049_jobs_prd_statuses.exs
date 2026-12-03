defmodule Actuator.Repo.Migrations.JobsPrdStatuses do
  use Ecto.Migration

  def up do
    alter table(:jobs) do
      add :relax_approved_by, :string
      add :relax_approved_at, :utc_datetime_usec
      add :restored_by, :string
    end

    execute "UPDATE jobs SET status = 'contained' WHERE status = 'succeeded'"
  end

  def down do
    execute "UPDATE jobs SET status = 'succeeded' WHERE status = 'contained'"

    alter table(:jobs) do
      remove :relax_approved_by
      remove :relax_approved_at
      remove :restored_by
    end
  end
end
