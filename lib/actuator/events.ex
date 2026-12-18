defmodule Actuator.Events do
  @moduledoc """
  Actuator's Comn event feed. Journal events retain their evidence IDs.
  Operational signals have a bounded, process-local history and never
  participate in the evidence chain.
  """
  use Agent
  import Ecto.Query, only: [from: 2]
  alias Comn.Events.{EventStruct, Registry}
  alias Actuator.{Journal, Repo}

  @limit 100
  def start_link(_), do: Agent.start_link(fn -> [] end, name: __MODULE__)

  def subscribe, do: Registry.subscribe(:actuator)

  def watch(scope), do: Registry.subscribe({:actuator, scope})
  def unwatch(scope), do: Elixir.Registry.unregister(Registry, {:actuator, scope})

  def publish(%EventStruct{} = event) do
    Registry.broadcast(:actuator, event)
    Registry.broadcast(event.topic, event)
    Registry.broadcast({:actuator, event.metadata[:transducer]}, event)

    if String.starts_with?(event.topic, "run.") do
      Registry.broadcast({:actuator, :runs}, event)
    end

    :ok
  end

  def signal(topic, %{transducer: name} = data) do
    event = EventStruct.new(:system, topic, data, :actuator, metadata: %{transducer: name})
    event = if data[:job_id], do: %{event | correlation_id: to_string(data.job_id)}, else: event
    Agent.cast(__MODULE__, fn events -> [event | Enum.take(events, 499)] end)
    publish(event)
  end

  def enrich(%EventStruct{} = event) do
    number =
      case event.correlation_id && Integer.parse(event.correlation_id) do
        {id, ""} when id > 0 and id <= 9_223_372_036_854_775_807 ->
          Repo.one(
            from j in Actuator.Jobs.Job,
              join: v in assoc(j, :version),
              where: j.id == ^id and j.transducer == ^event.metadata.transducer,
              select: v.number
          )

        _ ->
          event.data["number"]
      end

    %{event | metadata: Map.put(event.metadata, :policy_version, number)}
  end

  def envelope(%EventStruct{} = event) do
    event |> enrich() |> to_map()
  end

  def to_map(%EventStruct{} = event) do
    event |> Map.from_struct() |> Jason.encode!() |> Jason.decode!()
  end

  def recent(name) do
    signals =
      Agent.get(__MODULE__, fn events ->
        for e <- events, e.metadata.transducer == name, do: Map.from_struct(e)
      end)

    entries =
      Repo.all(
        from e in Journal.Entry,
          left_join: j in assoc(e, :job),
          left_join: v in assoc(j, :version),
          where: e.transducer == ^name,
          order_by: [desc: e.id],
          limit: @limit,
          select: {e.event, v.number}
      )

    recorded =
      for {event, number} <- entries do
        version = number || get_in(event, ["data", "number"])
        Map.put(event, "metadata", %{"transducer" => name, "policy_version" => version})
      end

    versions = Map.new(recorded, &{&1["correlation_id"], &1["metadata"]["policy_version"]})

    operational =
      for signal <- signals do
        version = signal.correlation_id && versions[signal.correlation_id]

        signal
        |> Map.put(:metadata, %{transducer: name, policy_version: version})
        |> Jason.encode!()
        |> Jason.decode!()
      end

    (recorded ++ operational)
    |> Enum.sort_by(& &1["timestamp"], :desc)
    |> Enum.take(@limit)
  end
end
