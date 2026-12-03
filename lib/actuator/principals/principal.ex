defmodule Actuator.Principals.Principal do
  @moduledoc """
  A named user holding capabilities (PRD §7): `author`, `approve`,
  `approve_relax`, `restore`, stored as a Tcl word list. `restore` is granted
  explicitly and never by default.
  """

  use Ecto.Schema
  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @capabilities ~w(author approve approve_relax restore)

  schema "principals" do
    field :name, :string
    field :capabilities, :string, default: ""

    timestamps(type: :utc_datetime)
  end

  @doc "The capabilities a principal may hold."
  @spec capabilities() :: [String.t()]
  def capabilities, do: @capabilities

  @doc false
  def changeset(principal, attrs) do
    principal
    |> cast(attrs, [:name, :capabilities])
    |> validate_required([:name])
    |> validate_format(:name, ~r/^[a-z0-9][a-z0-9._-]*$/,
      message: "must be lowercase letters, digits, dots, dashes or underscores"
    )
    |> validate_change(:capabilities, fn :capabilities, text ->
      case ExCpn.Tcl.words(text) do
        {:ok, words} ->
          case Enum.reject(words, &(&1 in @capabilities)) do
            [] -> []
            bad -> [capabilities: "unknown: #{Enum.join(bad, ", ")}"]
          end

        _ ->
          [capabilities: "must be a Tcl word list"]
      end
    end)
    |> unique_constraint(:name)
  end
end
