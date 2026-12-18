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
  `action.refused`, `run.confirmed`, `run.recovered`, `run.rejected`, `run.duplicate`,
  `run.restore_requested`, `run.restored`, `run.restore_failed`, `run.pending_approval`, `run.corroborated`,
  `run.relax_approved`, `run.gate_opened`, `version.accepted`, `version.approved`,
  `version.deployed`, `version.lineage`, `version.retired`.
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
  @lock_key {__MODULE__, :locked}
  @pending {__MODULE__, :pending_events}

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
      |> Map.put(:metadata, %{transducer: attrs[:transducer]})

    entry =
      serialized(fn -> append(event_map(event), topic, job_id, attrs[:transducer], at, 5) end)

    # The enclosing serialized transaction must commit before a remote
    # subscriber can read the job and resolve its version.
    if Process.get(@lock_key) && Repo.in_transaction?() do
      Process.put(@pending, [event | Process.get(@pending, [])])
    else
      Actuator.Events.publish(event)
    end

    entry
  end

  @doc """
  Runs `fun` holding the journal's append lock. `record!/1` inside `fun`
  appends without taking it again, so a caller can keep a database
  transaction and the chain lock in the same order throughout.
  """
  @spec serialized((-> result)) :: result when result: term
  def serialized(fun) when is_function(fun, 0) do
    if Process.get(@lock_key) do
      fun.()
    else
      # Single node (NFR-04): appends are serialized under one node-local lock,
      # so `prev` is always the head at insert time. The unique index on `prev`
      # stays as the guard against anything that slips by.
      :global.trans(
        {__MODULE__, self()},
        fn ->
          Process.put(@lock_key, true)

          try do
            result = fun.()

            unless match?({:error, _}, result) do
              Process.get(@pending, []) |> Enum.reverse() |> Enum.each(&Actuator.Events.publish/1)
            end

            {:done, result}
          after
            Process.delete(@pending)
            Process.delete(@lock_key)
          end
        end,
        [node()],
        :infinity
      )
      |> case do
        :aborted -> raise WriteError, message: "journal lock unavailable"
        {:done, result} -> result
      end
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

  @doc """
  A version's own entries (PRD PR-20): the no-job entries naming that
  transducer and version number — `version.accepted`, `version.approved`,
  `version.deployed`, `version.lineage`, `version.retired` — oldest first.
  """
  @spec for_version(String.t(), integer) :: [Entry.t()]
  def for_version(name, number) when is_binary(name) and is_integer(number) do
    Repo.all(
      from e in Entry,
        where: e.transducer == ^name and is_nil(e.job_id) and like(e.topic, "version.%"),
        order_by: e.id
    )
    |> Enum.filter(&(&1.event["data"]["number"] == number))
  end

  @doc "A job's entries, oldest first."
  @spec for_job(integer) :: [Entry.t()]
  def for_job(job_id), do: Repo.all(from e in Entry, where: e.job_id == ^job_id, order_by: e.id)

  @doc "Up to `limit` entries with an id after `id`, oldest first: the channel's pull cursor."
  @spec after_id(integer, pos_integer) :: [Entry.t()]
  def after_id(id, limit),
    do: Repo.all(from e in Entry, where: e.id > ^id, order_by: e.id, limit: ^limit)

  @doc "Entries recorded in a window, oldest first."
  @spec window(DateTime.t(), DateTime.t()) :: [Entry.t()]
  def window(from, to) do
    Repo.all(
      from e in Entry, where: e.recorded_at >= ^from and e.recorded_at <= ^to, order_by: e.id
    )
  end

  @doc """
  Recomputes every address in the list. The first entry's `prev` is taken as
  given. A later entry whose `prev` is not the address before it is a gap
  (entries of other runs sit between them in the chain) unless that `prev`
  names an entry elsewhere in the list, which is a reorder or a duplicate.
  """
  @spec verify([Entry.t()]) :: verification
  def verify(entries) do
    entries
    |> Enum.map(&{&1.prev, &1.address, &1.event})
    |> check_chain()
  end

  @type verification ::
          {:ok, %{entries: non_neg_integer, gaps: non_neg_integer}}
          | {:error, {:altered, non_neg_integer, String.t()}}

  @doc "The chain check over `{prev, address, event}` triples, oldest first."
  @spec check_chain([{String.t() | nil, String.t(), map}]) :: verification
  def check_chain(triples) do
    known = MapSet.new(triples, fn {_, address, _} -> address end)

    triples
    |> Enum.with_index()
    |> Enum.reduce_while({nil, 0}, fn {{prev, address, event}, i}, {last, gaps} ->
      cond do
        address(prev, event) != address -> {:halt, {:error, {:altered, i, address}}}
        is_nil(last) or prev == last -> {:cont, {address, gaps}}
        MapSet.member?(known, prev) -> {:halt, {:error, {:altered, i, address}}}
        true -> {:cont, {address, gaps + 1}}
      end
    end)
    |> case do
      {:error, _} = error -> error
      {_, gaps} -> {:ok, %{entries: length(triples), gaps: gaps}}
    end
  end

  @doc """
  Verifies the whole table in insertion order. Here a gap can only mean a
  deleted row, so it is an error, as is a first row with a `prev`.
  """
  @spec verify_all() :: verification | {:error, {:gap, non_neg_integer}}
  def verify_all do
    entries = Repo.all(from e in Entry, order_by: e.id)

    case {entries, verify(entries)} do
      {[%Entry{prev: prev} | _], _} when not is_nil(prev) -> {:error, {:gap, 0}}
      {_, {:ok, %{gaps: 0}} = ok} -> ok
      {_, {:ok, _}} -> {:error, {:gap, first_gap(entries)}}
      {_, error} -> error
    end
  end

  defp first_gap(entries) do
    entries
    |> Enum.chunk_every(2, 1, :discard)
    |> Enum.find_index(fn [a, b] -> b.prev != a.address end)
    |> Kernel.+(1)
  end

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
