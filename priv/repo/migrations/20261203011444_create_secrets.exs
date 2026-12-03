defmodule Actuator.Repo.Migrations.CreateSecrets do
  use Ecto.Migration

  def change do
    create table(:secrets) do
      add :name, :string, null: false
      # term_to_binary of a Comn.Secrets.LockedBlob; never plaintext
      add :locked, :binary, null: false
      timestamps(type: :utc_datetime)
    end

    create unique_index(:secrets, [:name])
  end
end
