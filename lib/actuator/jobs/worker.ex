defmodule Actuator.Jobs.Worker do
  @moduledoc """
  One queue worker. Drains the queue at start and whenever
  `Actuator.Jobs.enqueue/2` wakes it. Worker 1 first requeues jobs a dead
  worker left `running`. No query runs in a supervisor init, so an unmigrated
  database fails this worker, not the application.
  """
  use GenServer

  alias Actuator.Jobs

  @spec start_link(term) :: GenServer.on_start()
  def start_link(index), do: GenServer.start_link(__MODULE__, index)

  @impl true
  def init(index) do
    :ok = Phoenix.PubSub.subscribe(Actuator.PubSub, Jobs.wake_topic())
    {:ok, index, {:continue, :recover}}
  end

  @impl true
  def handle_continue(:recover, 1 = index) do
    _ = Jobs.recover()
    {:noreply, index, {:continue, :work}}
  end

  def handle_continue(:recover, index), do: {:noreply, index, {:continue, :work}}

  def handle_continue(:work, index) do
    :ok = Jobs.work()
    {:noreply, index}
  end

  @impl true
  def handle_info(:enqueued, index), do: {:noreply, index, {:continue, :work}}
  def handle_info(_other, index), do: {:noreply, index}
end
