defmodule Actuator.Journal.Rejections do
  @moduledoc """
  Journals listener rejections (PRD PR-02, decision S6-7) without letting an
  anonymous flood grow the chain without bound: the first rejection of a
  kind per transducer in a window is journaled as `run.rejected`; the rest
  are counted and the next journaled entry carries `suppressed`.
  """

  use GenServer

  alias Actuator.Journal

  @table __MODULE__
  @window_ms 60_000

  def start_link(_opts), do: GenServer.start_link(__MODULE__, [], name: __MODULE__)

  @impl true
  def init(_) do
    :ets.new(@table, [:named_table, :public, :set, read_concurrency: true])
    {:ok, nil}
  end

  @doc "Journals the rejection, or counts it when one of its kind was journaled within the window."
  @spec record(String.t(), String.t(), map) :: :ok
  def record(name, reason, data) when is_binary(name) and is_binary(reason) do
    key = {name, reason}
    now = System.os_time(:millisecond)

    case :ets.lookup(@table, key) do
      [{^key, since, count}] when now - since < @window_ms ->
        :ets.update_counter(@table, key, {3, 1})
        _ = count
        :ok

      found ->
        suppressed =
          case found do
            [{^key, _, count}] -> count
            [] -> 0
          end

        :ets.insert(@table, {key, now, 0})

        Journal.record!(%{
          topic: "run.rejected",
          transducer: name,
          data:
            data
            |> Map.merge(%{"transducer" => name, "reason" => reason})
            |> then(&if(suppressed > 0, do: Map.put(&1, "suppressed", suppressed), else: &1))
        })

        :ok
    end
  end

  @doc "Ends every window, so the next rejection of each kind is journaled. For tests."
  @spec expire_all() :: :ok
  def expire_all do
    :ets.foldl(fn {key, _, count}, _ -> :ets.insert(@table, {key, 0, count}) end, :ok, @table)
    :ok
  end
end
