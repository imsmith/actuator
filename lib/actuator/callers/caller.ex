defmodule Actuator.Callers.Caller do
  @moduledoc """
  A caller's credential for one transducer (PRD PR-02, §7): a name and the
  SHA-256 of a bearer token issued once. The token itself is never stored.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  schema "callers" do
    belongs_to :transducer, Actuator.Transducers.Transducer
    field :name, :string
    field :token_hash, :string, redact: true
    field :revoked_at, :utc_datetime_usec

    timestamps(type: :utc_datetime)
  end

  @doc false
  def changeset(caller, attrs) do
    caller
    |> cast(attrs, [:name, :token_hash, :revoked_at])
    |> validate_required([:name, :token_hash])
    |> validate_format(:name, ~r/^[a-z0-9][a-z0-9._-]*$/,
      message: "must be lowercase letters, digits, dots, dashes or underscores"
    )
    |> unique_constraint([:transducer_id, :name])
    |> unique_constraint(:token_hash)
  end
end
