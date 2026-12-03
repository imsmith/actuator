defmodule Actuator.Jobs.Worker do
  @moduledoc """
  One queue worker. Drains the queue at start and whenever
  `Actuator.Jobs.enqueue/2` wakes it. Worker 1, once per node boot, closes
  the runs a restart interrupted (`Actuator.Jobs.recover/0`); a later worker
  crash must not set back runs other workers are still driving. No query runs
  in a supervisor init, so an unmigrated database fails this worker, not the
  application.
  """
  use GenServer

  alias Actuator.Jobs

  @recovered {__MODULE__, :recovered}

  @doc "The persistent_term key that marks recovery done for this pool incarnation."
  @spec recovered_flag() :: tuple
  def recovered_flag, do: @recovered

  @spec start_link(term) :: GenServer.on_start()
  def start_link(index), do: GenServer.start_link(__MODULE__, index)

  @impl true
  def init(index) do
    :ok = Phoenix.PubSub.subscribe(Actuator.PubSub, Jobs.wake_topic())
    {:ok, index, {:continue, :recover}}
  end

  @impl true
  def handle_continue(:recover, 1 = index) do
    unless :persistent_term.get(@recovered, false) do
      _ = Jobs.recover()
      :persistent_term.put(@recovered, true)
    end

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
