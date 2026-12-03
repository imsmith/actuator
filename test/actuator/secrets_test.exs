defmodule Actuator.SecretsTest do
  use Actuator.DataCase, async: false
  alias Actuator.{Repo, Secrets}
  alias Actuator.Secrets.Secret

  test "put then fetch round-trips, and put replaces" do
    assert :ok = Secrets.put("fw-prod", "Bearer s3cret")
    assert {:ok, "Bearer s3cret"} = Secrets.fetch("fw-prod")
    assert :ok = Secrets.put("fw-prod", "Bearer rotated")
    assert {:ok, "Bearer rotated"} = Secrets.fetch("fw-prod")
    assert Secrets.exists?("fw-prod")
  end

  test "an unknown name is not found" do
    assert {:error, :not_found} = Secrets.fetch("nope")
    refute Secrets.exists?("nope")
  end

  test "the stored row never holds the plaintext" do
    :ok = Secrets.put("fw", "Bearer plaintext-marker")
    %Secret{locked: locked} = Repo.get_by!(Secret, name: "fw")
    refute locked =~ "plaintext-marker"
  end

  test "a blob locked under another key cannot be unlocked" do
    {pub, priv} = :crypto.generate_key(:eddsa, :ed25519)

    other = %Comn.Secrets.Key{
      id: binary_part(:crypto.hash(:blake2b, pub), 0, 16),
      algorithm: :ed25519,
      public: pub,
      private: priv
    }

    {:ok, locked} = Comn.Secrets.Local.lock("Bearer x", other)
    Repo.insert!(%Secret{name: "foreign", locked: :erlang.term_to_binary(locked)})
    assert {:error, :cannot_unlock} = Secrets.fetch("foreign")
  end

  test "names are validated and listed sorted" do
    assert {:error, %Ecto.Changeset{}} = Secrets.put("Bad Name", "x")
    :ok = Secrets.put("b", "1")
    :ok = Secrets.put("a", "2")
    assert Secrets.list_names() == ["a", "b"]
  end

  test "a corrupted blob cannot be unlocked and does not raise" do
    :ok = Secrets.put("c", "Bearer x")
    %Secret{locked: blob} = row = Repo.get_by!(Secret, name: "c")
    locked = :erlang.binary_to_term(blob)
    tampered = %{locked | encrypted: :crypto.strong_rand_bytes(byte_size(locked.encrypted))}
    row |> Ecto.Changeset.change(locked: :erlang.term_to_binary(tampered)) |> Repo.update!()
    assert {:error, :cannot_unlock} = Secrets.fetch("c")
  end
end
