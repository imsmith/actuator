defmodule Actuator.Channel do
  @moduledoc """
  The channel between an authoring environment and an Actuator instance
  (PRD PR-19, D9): HTTPS with one bearer credential per pair, held in the
  secrets broker on both sides. The runtime announces itself in a channel
  file (`url credential`, mode 0600) so a colocated environment needs no
  configuration; a remote one is configured with the address and the
  credential's secret name.

  Config `:actuator, Actuator.Channel`: `file:` (the channel file),
  `url:` and `credential_secret:` (client side, explicit), `insecure:`
  (allow a plain `http` url; dev and test only).
  """

  alias Actuator.Secrets

  @secret_name "channel"

  @doc "The secret name the channel credential is stored under."
  @spec secret_name() :: String.t()
  def secret_name, do: @secret_name

  @doc "This instance's channel credential; created on first use."
  @spec credential() :: String.t()
  def credential do
    case Secrets.fetch(@secret_name) do
      {:ok, value} ->
        value

      {:error, :not_found} ->
        value = :crypto.strong_rand_bytes(32) |> Base.url_encode64(padding: false)
        :ok = Secrets.put(@secret_name, value)
        value
    end
  end

  @default_file "/var/lib/actuator/channel"

  @doc "The channel file path from config, `#{@default_file}` by default."
  @spec channel_file() :: Path.t()
  def channel_file, do: Keyword.get(config(), :file) || @default_file

  @doc "Whether a plain http url is accepted (dev and test)."
  @spec insecure?() :: boolean
  def insecure?, do: Keyword.get(config(), :insecure, false) == true

  @doc false
  def config, do: Application.get_env(:actuator, __MODULE__, [])
end
