defmodule Actuator.Repo.Migrations.SystemCapabilities do
  use Ecto.Migration

  # PRD PR-05, §7: restore and approve_relax are never granted by default.
  def up,
    do: execute("UPDATE principals SET capabilities = 'author approve' WHERE name = 'system'")

  def down,
    do:
      execute(
        "UPDATE principals SET capabilities = 'author approve approve_relax restore' WHERE name = 'system'"
      )
end
