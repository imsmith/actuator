defmodule Actuator.Repo.Migrations.ApiSpecsSecretName do
  use Ecto.Migration

  def change do
    alter table(:api_specs) do
      remove :auth_header, :string
      add :secret_name, :string
    end
  end
end
