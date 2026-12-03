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
    File.write!(file, "#{ActuatorWeb.Endpoint.public_url()} #{Channel.credential()}\n")
    File.chmod!(file, 0o600)
    {:ok, file}
  end

  @impl true
  def terminate(_reason, file) do
    _ = File.rm(file)
    :ok
  end
end
