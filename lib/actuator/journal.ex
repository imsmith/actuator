defmodule Actuator.Journal do
  @moduledoc """
  The evidence journal (PRD PR-09, D8): every run event as a
  `Comn.Events.EventStruct`, appended to one content-addressed chain in
  SQLite before the next event in that run proceeds.

  `address` is SHA-256 over the `Comn.Merkel` canonical bytes of
  `{prev, event}`, so each entry commits to everything before it. Entries
  are never updated or deleted; `verify_all/0` recomputes the whole chain.
  Reads as of an instant are queries over `recorded_at`.

  Topics: `run.accepted`, `run.token`, `action.snapshot`, `action.request`,
  `action.response`, `action.failed`, `run.reversal`, `run.terminal`,
  `run.confirmed`, `run.recovered`.
  """

  import Ecto.Query, only: [from: 2]

  alias Actuator.Journal.Entry
  alias Actuator.Repo
  alias Comn.Events.EventStruct

  defmodule WriteError do
    @moduledoc "The journal could not be written. No new run may start until it can."
    defexception [:message]
  end

  @event_keys ~w(id timestamp type topic source data correlation_id schema version)

  @doc """
  Appends one event. `attrs`: `:topic` (required), `:data` (map), `:job_id`,
  `:transducer`, `:at` (DateTime, default now). Raises `WriteError` when
  the row cannot be written.
  """
  @spec record!(map) :: Entry.t()
  def record!(attrs) when is_map(attrs) do
    topic = Map.fetch!(attrs, :topic)
    at = Map.get(attrs, :at) || DateTime.utc_now()
    job_id = Map.get(attrs, :job_id)

    event =
      EventStruct.new(:domain, topic, Map.get(attrs, :data, %{}), :actuator)
      |> Map.put(:timestamp, DateTime.to_iso8601(at))
      |> Map.put(:correlation_id, job_id && to_string(job_id))
      |> event_map()

    # Single node (NFR-04): appends are serialized in the caller under one
    # node-local lock, so `prev` is always the head at insert time. The
    # unique index on `prev` stays as the guard against anything that slips by.
    :global.trans(
      {__MODULE__, self()},
      fn ->
        append(event, topic, job_id, Map.get(attrs, :transducer), at, 5)
      end,
      [node()],
      :infinity
    )
    |> case do
      :aborted -> raise WriteError, message: "journal lock unavailable"
      entry -> entry
    end
  end

  # ponytail: one global chain, one node-local lock; a multi-node journal needs a sequencer
  defp append(event, topic, job_id, transducer, at, attempts_left) do
    prev = head()
    address = address(prev, event)

    entry = %Entry{
      job_id: job_id,
      transducer: transducer,
      topic: topic,
      event: event,
      prev: prev,
      address: address,
      recorded_at: at
    }

    case Repo.insert(entry) do
      {:ok, entry} ->
        :telemetry.execute([:actuator, :journal, :recorded], %{count: 1}, %{
          topic: topic,
          event: event
        })

        entry

      {:error, _changeset} when attempts_left > 0 ->
        append(event, topic, job_id, transducer, at, attempts_left - 1)

      {:error, changeset} ->
        raise WriteError, message: "journal write refused: #{inspect(changeset.errors)}"
    end
  rescue
    e in Ecto.ConstraintError ->
      if attempts_left > 0 do
        append(event, topic, job_id, transducer, at, attempts_left - 1)
      else
        reraise WriteError,
                [message: "journal write lost the chain race: #{Exception.message(e)}"],
                __STACKTRACE__
      end

    e in [Exqlite.Error, DBConnection.ConnectionError] ->
      reraise WriteError,
              [message: "journal unavailable: #{Exception.message(e)}"],
              __STACKTRACE__
  end

  @doc "The latest address, or nil before the first entry."
  @spec head() :: String.t() | nil
  def head, do: Repo.one(from e in Entry, order_by: [desc: e.id], limit: 1, select: e.address)

  @doc "A job's entries, oldest first."
  @spec for_job(integer) :: [Entry.t()]
  def for_job(job_id), do: Repo.all(from e in Entry, where: e.job_id == ^job_id, order_by: e.id)

  @doc "Entries recorded in a window, oldest first."
  @spec window(DateTime.t(), DateTime.t()) :: [Entry.t()]
  def window(from, to) do
    Repo.all(
      from e in Entry, where: e.recorded_at >= ^from and e.recorded_at <= ^to, order_by: e.id
    )
  end

  @doc "Recomputes every address in the list; the first entry's `prev` is taken as given."
  @spec verify([Entry.t()]) :: :ok | {:error, {:altered, non_neg_integer, String.t()}}
  def verify(entries) do
    entries
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, nil}, fn {e, i}, {:ok, expected_prev} ->
      prev_ok? = is_nil(expected_prev) or e.prev == expected_prev

      if prev_ok? and address(e.prev, e.event) == e.address,
        do: {:cont, {:ok, e.address}},
        else: {:halt, {:error, {:altered, i, e.address}}}
    end)
    |> case do
      {:ok, _} -> :ok
      error -> error
    end
  end

  @doc "Verifies the whole table in insertion order."
  @spec verify_all() :: :ok | {:error, term}
  def verify_all, do: Repo.all(from e in Entry, order_by: e.id) |> verify()

  @doc "A job's status as of an instant, from its terminal events."
  @spec status_as_of(integer, DateTime.t()) :: String.t()
  def status_as_of(job_id, instant) do
    entries =
      Repo.all(
        from e in Entry,
          where: e.job_id == ^job_id and e.recorded_at <= ^instant,
          order_by: e.id,
          select: {e.topic, e.event}
      )

    entries
    |> Enum.reverse()
    |> Enum.find_value(fn
      {t, %{"data" => %{"status" => s}}} when t in ["run.terminal", "run.restored"] -> s
      _ -> nil
    end)
    |> case do
      nil ->
        if Enum.any?(entries, &(elem(&1, 0) == "run.accepted")), do: "running", else: "unknown"

      status ->
        status
    end
  end

  @doc "The content address of an event following `prev`."
  @spec address(String.t() | nil, map) :: String.t()
  def address(prev, event) when is_map(event) do
    bytes = Comn.Merkel.to_content({prev, Map.take(event, @event_keys)})
    :crypto.hash(:sha256, bytes) |> Base.encode16(case: :lower)
  end

  @doc "The stored shape of an `EventStruct`: string keys, the chained fields only."
  @spec event_map(EventStruct.t()) :: map
  def event_map(%EventStruct{} = e) do
    %{
      "id" => e.id,
      "timestamp" => e.timestamp,
      "type" => to_string(e.type),
      "topic" => e.topic,
      "source" => to_string(e.source),
      "data" => e.data,
      "correlation_id" => e.correlation_id,
      "schema" => e.schema,
      "version" => e.version
    }
  end
end
