defmodule Actuator.Jobs.Worker do
  @moduledoc """
  One queue worker. Drains the queue at start and whenever
  `Actuator.Jobs.enqueue/2` wakes it.
  """
  use GenServer

  alias Actuator.Jobs

  @spec start_link(term) :: GenServer.on_start()
  def start_link(index), do: GenServer.start_link(__MODULE__, index)

  @impl true
  def init(index) do
    :ok = Phoenix.PubSub.subscribe(Actuator.PubSub, Jobs.wake_topic())
    {:ok, index, {:continue, :work}}
  end

  @impl true
  def handle_continue(:work, index) do
    :ok = Jobs.work()
    {:noreply, index}
  end

  @impl true
  def handle_info(:enqueued, index), do: {:noreply, index, {:continue, :work}}
  def handle_info(_other, index), do: {:noreply, index}
end
