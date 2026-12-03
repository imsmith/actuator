defmodule Actuator.Channel.Announce do
  @moduledoc """
  Writes `url credential` to the channel file when the runtime starts and
  removes it on shutdown, so a colocated authoring environment finds the
  instance without configuration (PRD PR-19). Runs after the endpoint.
  """

  use GenServer

  alias Actuator.Channel

  @spec start_link(keyword) :: GenServer.on_start()
  def start_link(opts) when is_list(opts) do
    case Keyword.get(opts, :name, __MODULE__) do
      nil -> GenServer.start_link(__MODULE__, nil)
      name -> GenServer.start_link(__MODULE__, nil, name: name)
    end
  end

  def start_link(_), do: start_link([])

  @impl true
  def init(_) do
    Process.flag(:trap_exit, true)
    file = Channel.channel_file()
    File.mkdir_p!(Path.dirname(file))
    # Mode first, then the credential: no instant at which the file is readable by others.
    File.touch!(file)
    File.chmod!(file, 0o600)
    File.write!(file, "#{public_url()} #{Channel.credential()}\n")
    {:ok, file}
  end

  # Behind a TLS terminator the announced url is the https one the operator configures.
  defp public_url do
    Keyword.get(Channel.config(), :public_url) || ActuatorWeb.Endpoint.public_url()
  end

  @impl true
  def terminate(_reason, file) do
    _ = File.rm(file)
    :ok
  end
end
