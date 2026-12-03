defmodule Actuator.Principals do
  @moduledoc """
  Principals (PRD §7): named users holding capabilities, known to both
  deployables. `system` exists from the first migration with every
  capability; it is the author and approver of the legacy create path.
  """

  import Ecto.Query, only: [from: 2]

  alias Actuator.Principals.Principal
  alias Actuator.Repo

  @doc "Creates a principal with the given capabilities."
  @spec create(String.t(), [String.t()]) :: {:ok, Principal.t()} | {:error, Ecto.Changeset.t()}
  def create(name, capabilities) when is_binary(name) and is_list(capabilities) do
    %Principal{}
    |> Principal.changeset(%{name: name, capabilities: encode(capabilities)})
    |> Repo.insert()
  end

  @doc "A principal by name, or nil."
  @spec get(String.t()) :: Principal.t() | nil
  def get(name), do: Repo.get_by(Principal, name: name)

  @doc "All principals by name."
  @spec list() :: [Principal.t()]
  def list, do: Repo.all(from p in Principal, order_by: p.name)

  @doc "Whether the named principal holds the capability. Unknown names hold none."
  @spec can?(String.t(), String.t()) :: boolean
  def can?(name, capability) do
    case get(name) do
      nil -> false
      %Principal{capabilities: caps} -> capability in decode(caps)
    end
  end

  @doc "Capabilities as the stored Tcl word list."
  @spec encode([String.t()]) :: String.t()
  def encode(capabilities), do: Enum.join(capabilities, " ")

  @doc "The stored word list as a list."
  @spec decode(String.t() | nil) :: [String.t()]
  def decode(nil), do: []

  def decode(text) do
    case ExCpn.Tcl.words(text) do
      {:ok, words} -> words
      _ -> []
    end
  end
end
