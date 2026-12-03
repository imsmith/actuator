defmodule Actuator.Secrets do
  @moduledoc """
  Named credentials (PRD PR-15). A value is locked with `Comn.Secrets.Local`
  under the deployment's key and stored as a blob; it is unlocked at call
  time and never written anywhere else. The key is derived from the seed in
  `config :actuator, Actuator.Secrets` (`ACTUATOR_SECRETS_SEED` in prod).
  """

  import Ecto.Query, only: [from: 2]

  alias Actuator.Repo
  alias Actuator.Secrets.Secret
  alias Comn.Secrets.{Key, Local}

  @doc "Locks `value` under the deployment key and stores it as `name`, replacing any previous value."
  @spec put(String.t(), String.t()) :: :ok | {:error, Ecto.Changeset.t()}
  def put(name, value) when is_binary(name) and is_binary(value) do
    {:ok, locked} = Local.lock(value, key())
    blob = :erlang.term_to_binary(locked)

    changeset =
      (Repo.get_by(Secret, name: name) || %Secret{})
      |> Secret.changeset(%{name: name})
      |> Ecto.Changeset.put_change(:locked, blob)

    case Repo.insert_or_update(changeset) do
      {:ok, _} -> :ok
      {:error, _} = err -> err
    end
  end

  @doc "Unlocks the named value."
  @spec fetch(String.t()) :: {:ok, String.t()} | {:error, :not_found | :cannot_unlock}
  def fetch(name) do
    case Repo.get_by(Secret, name: name) do
      nil ->
        {:error, :not_found}

      %Secret{locked: blob} ->
        with %Comn.Secrets.LockedBlob{} = locked <- safe_term(blob),
             {:ok, value} <- safe_unlock(locked) do
          {:ok, value}
        else
          _ -> {:error, :cannot_unlock}
        end
    end
  end

  @spec exists?(String.t()) :: boolean
  def exists?(name), do: Repo.exists?(from s in Secret, where: s.name == ^name)

  @spec list_names() :: [String.t()]
  def list_names, do: Repo.all(from s in Secret, select: s.name, order_by: s.name)

  @doc "The deployment key, derived from the configured 32-byte seed."
  @spec key() :: Key.t()
  def key do
    seed =
      Application.fetch_env!(:actuator, __MODULE__)
      |> Keyword.fetch!(:seed)
      |> Base.decode64!()

    byte_size(seed) == 32 || raise ArgumentError, "Actuator.Secrets seed must decode to 32 bytes"
    {pub, priv} = :crypto.generate_key(:eddsa, :ed25519, seed)

    %Key{
      id: binary_part(:crypto.hash(:blake2b, pub), 0, 16),
      algorithm: :ed25519,
      public: pub,
      private: priv
    }
  end

  # A corrupted blob must never raise: a crypto error's stacktrace can carry key material.
  defp safe_unlock(locked) do
    Local.unlock(locked, key())
  rescue
    _ -> {:error, :cannot_unlock}
  end

  defp safe_term(blob) do
    :erlang.binary_to_term(blob, [:safe])
  rescue
    ArgumentError -> nil
  end
end
