defmodule Actuator.Repo.Migrations.AddSlotsToBindings do
  use Ecto.Migration

  def change do
    alter table(:bindings) do
      # Tcl word list of alternating `slot field` pairs; empty means the whole token is the request.
      add :slots, :text
    end
  end
end
