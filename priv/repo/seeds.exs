# Script for populating the database. You can run it as:
#
#     mix run priv/repo/seeds.exs
#
# Inside the script, you can read and write to any of your
# repositories directly:
#
#     Actuator.Repo.insert!(%Actuator.SomeSchema{})
#
# We recommend using the bang functions (`insert!`, `update!`
# and so on) as they will fail if something goes wrong.

# Principals for the authoring environment (PRD §7). `system` comes from the migration.
for {name, caps} <- [{"alice", ["author", "approve"]}, {"bob", ["approve"]}] do
  case Actuator.Principals.get(name) do
    nil -> {:ok, _} = Actuator.Principals.create(name, caps)
    _ -> :ok
  end
end
