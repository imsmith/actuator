defmodule Actuator.Callers do
  @moduledoc """
  Caller credentials (PRD PR-02, §7): one or more per transducer, each
  identifying a caller. A token is random, shown once, and stored only as
  its SHA-256; authentication is a hash lookup bound to the transducer.
  """

  import Ecto.Query, only: [from: 2]

  alias Actuator.Callers.Caller
  alias Actuator.Repo
  alias Actuator.Transducers.Transducer

  @doc "Issues a credential for `name` on the transducer, replacing any earlier one of that name. The token is returned once."
  @spec issue(Transducer.t(), String.t()) ::
          {:ok, String.t(), Caller.t()} | {:error, Ecto.Changeset.t()}
  def issue(%Transducer{id: tid}, name) when is_binary(name) do
    token = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
    attrs = %{name: name, token_hash: hash(token), revoked_at: nil}

    existing = Repo.get_by(Caller, transducer_id: tid, name: name)

    (existing || %Caller{transducer_id: tid})
    |> Caller.changeset(attrs)
    |> Repo.insert_or_update()
    |> case do
      {:ok, caller} -> {:ok, token, caller}
      error -> error
    end
  end

  @doc "The caller a token identifies on this transducer, if any and not revoked."
  @spec authenticate(String.t(), Transducer.t()) :: {:ok, Caller.t()} | :error
  def authenticate(token, %Transducer{id: tid}) when is_binary(token) do
    case Repo.get_by(Caller, token_hash: hash(token)) do
      %Caller{transducer_id: ^tid, revoked_at: nil} = caller -> {:ok, caller}
      _ -> :error
    end
  end

  def authenticate(_, _), do: :error

  @doc "Revokes a credential; the row stays as a record."
  @spec revoke(Caller.t()) :: {:ok, Caller.t()} | {:error, Ecto.Changeset.t()}
  def revoke(%Caller{} = caller),
    do: caller |> Ecto.Changeset.change(revoked_at: DateTime.utc_now()) |> Repo.update()

  @doc "A transducer's callers by name."
  @spec list(Transducer.t()) :: [Caller.t()]
  def list(%Transducer{id: tid}),
    do: Repo.all(from c in Caller, where: c.transducer_id == ^tid, order_by: c.name)

  @doc "Fetches by id; raises when missing."
  @spec get!(integer | String.t()) :: Caller.t()
  def get!(id), do: Repo.get!(Caller, id)

  defp hash(token), do: :crypto.hash(:sha256, token) |> Base.encode16(case: :lower)
end
