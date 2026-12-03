defmodule Actuator.Jobs.Pool do
  @moduledoc """
  `:workers` (config, default 4) `Actuator.Jobs.Worker` processes. Zero
  workers means jobs are only run by explicit `Actuator.Jobs.work/0` calls,
  which is how tests run them inside the SQL sandbox. The first worker, once
  per node boot, closes the runs a restart left `running` by setting them back.
  """
  use Supervisor

  alias Actuator.Jobs.Worker

  @spec start_link(term) :: Supervisor.on_start()
  def start_link(_), do: Supervisor.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_) do
    # A pool restart killed every worker, so nothing is driving a running job:
    # let Worker 1 recover again. No query runs here.
    :persistent_term.erase(Worker.recovered_flag())
    n = Application.get_env(:actuator, :workers, 4)
    children = for i <- 1..n//1, do: Supervisor.child_spec({Worker, i}, id: {Worker, i})
    Supervisor.init(children, strategy: :one_for_one)
  end
end
