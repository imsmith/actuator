defmodule Actuator.Repo.Migrations.VersionsAuthorRecordPoliciesRule do
  use Ecto.Migration

  def change do
    alter table(:transducer_versions) do
      add :author_record, :text
      add :policies, :text
      add :rule, :text
    end
  end
end
