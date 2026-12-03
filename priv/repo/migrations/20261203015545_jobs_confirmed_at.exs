defmodule Actuator.Repo.Migrations.JobsConfirmedAt do
  use Ecto.Migration

  def change do
    alter table(:jobs) do
      add :confirmed_at, :utc_datetime_usec
    end
  end
end
