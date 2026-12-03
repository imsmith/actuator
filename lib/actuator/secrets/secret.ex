defmodule Actuator.Secrets.Secret do
  @moduledoc "A named credential, stored only as a locked blob."
  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "secrets" do
    field :name, :string
    field :locked, :binary, redact: true
    timestamps(type: :utc_datetime)
  end

  @name_format ~r/^[a-z0-9][a-z0-9-]*$/

  @doc "Validates the name; `locked` is set by `Actuator.Secrets`, never cast."
  @spec changeset(t, map) :: Ecto.Changeset.t()
  def changeset(secret, attrs) do
    secret
    |> cast(attrs, [:name])
    |> validate_required([:name])
    |> validate_format(:name, @name_format,
      message: "must be lowercase letters, digits, and dashes"
    )
    |> unique_constraint(:name)
  end
end
