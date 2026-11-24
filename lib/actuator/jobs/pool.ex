defmodule Actuator.Jobs.Pool do
  @moduledoc """
  `:workers` (config, default 4) `Actuator.Jobs.Worker` processes. Zero
  workers means jobs are only run by explicit `Actuator.Jobs.work/0` calls,
  which is how tests run them inside the SQL sandbox. On start, jobs a dead
  worker left `running` go back to `queued`.
  """
  use Supervisor

  alias Actuator.Jobs
  alias Actuator.Jobs.Worker

  @spec start_link(term) :: Supervisor.on_start()
  def start_link(_), do: Supervisor.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(_) do
    n = Application.get_env(:actuator, :workers, 4)
    if n > 0, do: Jobs.recover()
    children = for i <- 1..n//1, do: Supervisor.child_spec({Worker, i}, id: {Worker, i})
    Supervisor.init(children, strategy: :one_for_one)
  end
end
