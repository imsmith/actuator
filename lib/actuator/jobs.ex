defmodule Actuator.Jobs do
  @moduledoc """
  The queue between the listener and the transducers.

  A request becomes a `Job` row in `queued`. Workers (`Actuator.Jobs.Worker`)
  claim one row at a time, run the transducer on that one token in a fresh
  `ExCpn.Instance` that dies with the job, and record the outcome. No process
  holds a backlog: the table is the queue and the only state.

  Outcome codes follow the downstream request. A 2xx run is `200` with the
  final marking. A downstream non-2xx passes its status and body through. A
  downstream timeout is `504`, any other transport failure `502`, and
  anything else `500`. A run that exceeds the transducer's time budget is
  `504`.

  A run that did not complete is set back from its snapshots
  (`Actuator.Jobs.Reversal`): status `reversed` when every completed action
  was set back, `failed` otherwise, with `"reversed"` and `"left_in_effect"`
  in the result.

  Status changes broadcast `{:job, name, job}` on `topic(name)`.
  """

  import Ecto.Query, warn: false

  alias Actuator.Journal
  alias Actuator.Jobs.{Corroboration, Dedupe, Gate, Job, Reversal, Snapshot}
  alias Actuator.Repo
  alias Actuator.Transducers
  alias Actuator.Transducers.{Telemetry, Transducer}
  alias Actuator.Versions

  @wake "jobs"

  @doc "PubSub topic that wakes workers."
  @spec wake_topic() :: String.t()
  def wake_topic, do: @wake

  @doc "PubSub topic carrying `{:job, name, job}` for one transducer."
  @spec topic(String.t()) :: String.t()
  def topic(name), do: "jobs:" <> name

  @doc "Queues one token for a transducer and wakes the workers. `opts`: `:caller` (the credential's name). A repeated detection id returns the existing job."
  @spec enqueue(Transducer.t(), map, keyword) :: Job.t()
  def enqueue(%Transducer{} = t, token, opts \\ []) when is_map(token) do
    {_, job} = enqueue_detection(t, token, opts)
    job
  end

  @doc """
  Queues a detection (PRD PR-07): `{:ok, job}`, or `{:duplicate, job}` when
  the deployed version names a detection-id field and a job with that id was
  accepted within the transducer's window. The check runs under the chain
  lock, inside the same transaction as the insert, so two identical
  detections at the same moment start one run.
  """
  @spec enqueue_detection(Transducer.t(), map, keyword) :: {:ok, Job.t()} | {:duplicate, Job.t()}
  def enqueue_detection(%Transducer{} = t, token, opts \\ []) when is_map(token) do
    caller = Keyword.get(opts, :caller)

    # The chain lock is taken before the database transaction and held across
    # it, so no worker can wait on our write lock while we wait on its chain lock.
    job =
      Journal.serialized(fn ->
        Repo.transaction(fn ->
          # Read inside the lock: a deploy that committed after the caller loaded `t`
          # must not hand this token to a version it already retired.
          version_id =
            Repo.one(from x in Transducer, where: x.id == ^t.id, select: x.current_version_id) ||
              raise("#{t.name} has no deployed version")

          detection_id = Dedupe.key(Repo.get!(Actuator.Versions.Version, version_id), token)

          with key when is_binary(key) <- detection_id,
               %Job{} = existing <- Dedupe.existing(t, key) do
            Repo.rollback({:duplicate, existing})
          end

          job =
            Repo.insert!(%Job{
              transducer_id: t.id,
              version_id: version_id,
              transducer: t.name,
              token: token,
              caller: caller,
              detection_id: detection_id,
              status: "queued"
            })

          Journal.record!(%{
            topic: "run.accepted",
            job_id: job.id,
            transducer: t.name,
            data: %{"token" => token, "caller" => caller, "detection_id" => detection_id}
          })

          Journal.record!(%{
            topic: "run.token",
            job_id: job.id,
            transducer: t.name,
            data: %{"place" => t.entry_place}
          })

          job
        end)
      end)
      |> case do
        {:ok, job} ->
          job

        {:error, {:duplicate, _} = duplicate} ->
          duplicate

        {:error, reason} ->
          raise Journal.WriteError, message: "journal unavailable: #{inspect(reason)}"
      end

    case job do
      {:duplicate, _} = duplicate ->
        duplicate

      %Job{} ->
        broadcast(job)
        Phoenix.PubSub.broadcast(Actuator.PubSub, @wake, :enqueued)
        {:ok, job}
    end
  end

  @doc "A job by transducer name and id, or `nil`."
  @spec get(String.t(), integer | String.t()) :: Job.t() | nil
  def get(name, id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> get(name, n)
      _ -> nil
    end
  end

  def get(name, id) when is_integer(id),
    do: Job |> Repo.get_by(id: id, transducer: name) |> Repo.preload(:version)

  @doc "The latest job of a transducer carrying that detection id (PRD PR-07), or nil."
  @spec by_detection(String.t(), String.t()) :: Job.t() | nil
  def by_detection(name, detection_id) when is_binary(name) and is_binary(detection_id) do
    Repo.one(
      from j in Job,
        where: j.transducer == ^name and j.detection_id == ^detection_id,
        order_by: [desc: j.id],
        limit: 1,
        preload: :version
    )
  end

  @doc """
  Records one caller's corroboration for the relax a run is paused at (PRD
  PR-08). Callers count by distinct credential; the same caller again counts
  once. Journal first (PR-09), then the signal; wakes the gate.
  """
  @spec corroborate(String.t(), integer | String.t(), String.t()) ::
          {:ok, Gate.counts()} | {:error, :not_found | {:status, String.t()}}
  def corroborate(name, id, caller) when is_binary(caller) do
    Journal.serialized(fn ->
      case get(name, id) do
        nil ->
          {:error, :not_found}

        %Job{status: "pending_approval", pending_transition: transition} = job
        when is_binary(transition) ->
          counts = Gate.counts(job)
          new? = not Enum.member?(Gate.corroborators(job), caller)
          n = if new?, do: counts.corroborations + 1, else: counts.corroborations

          Journal.record!(%{
            topic: "run.corroborated",
            job_id: job.id,
            transducer: name,
            data: %{
              "transition" => transition,
              "caller" => caller,
              "corroborations" => n,
              "required" => counts.required
            }
          })

          Repo.insert!(
            %Corroboration{
              job_id: job.id,
              transition: transition,
              kind: "corroboration",
              name: caller
            },
            on_conflict: :nothing,
            conflict_target: [:job_id, :transition, :kind, :name]
          )

          Gate.changed(job.id)
          broadcast(job)
          {:ok, %{counts | corroborations: n}}

        %Job{status: status} ->
          {:error, {:status, status}}
      end
    end)
  end

  @doc "A principal holding `approve_relax` approves the relax a run is paused at (PRD PR-08). Journal first; wakes the gate."
  @spec approve_relax(Job.t(), String.t()) ::
          {:ok, Job.t()} | {:error, :forbidden | :already_approved | {:status, String.t()}}
  def approve_relax(%Job{id: id}, by) when is_binary(by) do
    Journal.serialized(fn ->
      job = Repo.get!(Job, id)

      cond do
        not Actuator.Principals.can?(by, "approve_relax") ->
          {:error, :forbidden}

        job.status != "pending_approval" or is_nil(job.pending_transition) ->
          {:error, {:status, job.status}}

        is_binary(Gate.counts(job).approved_by) ->
          {:error, :already_approved}

        true ->
          Journal.record!(%{
            topic: "run.relax_approved",
            job_id: job.id,
            transducer: job.transducer,
            data: %{"transition" => job.pending_transition, "by" => by}
          })

          Repo.insert!(%Corroboration{
            job_id: job.id,
            transition: job.pending_transition,
            kind: "approval",
            name: by
          })

          job =
            job
            |> Ecto.Changeset.change(relax_approved_by: by, relax_approved_at: DateTime.utc_now())
            |> Repo.update!()

          Gate.changed(job.id)
          broadcast(job)
          {:ok, job}
      end
    end)
  end

  @doc """
  Restores a contained run (PRD PR-05): a principal holding `restore` writes
  every before-state back, newest first, exactly as reversal does, and the
  run ends `restored`. The decision, the principal and the reason are
  journaled as `run.restored`. A set-back that fails leaves the run
  `contained` and journals `run.restore_failed` naming what still stands.
  """
  @spec restore(Job.t(), String.t(), String.t()) ::
          {:ok, Job.t()}
          | {:error,
             :forbidden | :reason_required | {:status, String.t()} | {:left_in_effect, [map]}}
  def restore(%Job{id: id}, by, reason) when is_binary(by) and is_binary(reason) do
    # One restoration of a run at a time; the status is read under the lock.
    :global.trans({{__MODULE__, :restore}, id}, fn ->
      job = Repo.get!(Job, id)

      cond do
        not Actuator.Principals.can?(by, "restore") -> {:error, :forbidden}
        String.trim(reason) == "" -> {:error, :reason_required}
        job.status != "contained" -> {:error, {:status, job.status}}
        true -> do_restore(job, by, String.trim(reason))
      end
    end)
  end

  defp do_restore(job, by, reason) do
    # The decision is on record before any set-back goes out (PRD PR-09).
    Journal.record!(%{
      topic: "run.restore_requested",
      job_id: job.id,
      transducer: job.transducer,
      data: %{"by" => by, "reason" => reason}
    })

    outcome = Reversal.reverse(job, kind: :restoration)
    at = DateTime.utc_now()

    data = %{
      "by" => by,
      "reason" => reason,
      "at" => DateTime.to_iso8601(at),
      "reversed" => outcome.reversed,
      "left_in_effect" => outcome.left_in_effect
    }

    case outcome.left_in_effect do
      [] ->
        Journal.record!(%{
          topic: "run.restored",
          job_id: job.id,
          transducer: job.transducer,
          data: Map.put(data, "status", "restored")
        })

        job =
          job
          |> Ecto.Changeset.change(status: "restored", restored_by: by)
          |> Repo.update!()

        Telemetry.restored(%{transducer: job.transducer, job_id: job.id, by: by})
        broadcast(job)
        {:ok, job}

      left ->
        Journal.record!(%{
          topic: "run.restore_failed",
          job_id: job.id,
          transducer: job.transducer,
          data: data
        })

        {:error, {:left_in_effect, left}}
    end
  end

  @doc """
  Records a caller's containment confirmation for a contained job (PRD
  PR-10, D5). Ends the MTTC clock. Only a `contained` job, only once.
  """
  @spec confirm(String.t(), integer | String.t(), keyword) ::
          {:ok, Job.t()} | {:error, :not_found | :already_confirmed | {:status, String.t()}}
  def confirm(name, id, opts \\ []) do
    at = Keyword.get(opts, :at) || DateTime.utc_now()

    # Read, journal and update under the chain lock: two confirmations at once
    # cannot both see `confirmed_at` empty.
    Journal.serialized(fn ->
      case get(name, id) do
        nil ->
          {:error, :not_found}

        %Job{confirmed_at: %DateTime{}} ->
          {:error, :already_confirmed}

        %Job{status: "contained"} = job ->
          Journal.record!(%{topic: "run.confirmed", job_id: job.id, transducer: name, at: at})
          job = job |> Ecto.Changeset.change(confirmed_at: at) |> Repo.update!()
          Telemetry.confirmed(%{transducer: name, job_id: job.id})
          broadcast(job)
          {:ok, job}

        %Job{status: status} ->
          {:error, {:status, status}}
      end
    end)
  end

  @doc "True when the queued jobs have reached `:queue_capacity` (PRD NFR-02)."
  @spec queue_full?() :: boolean
  def queue_full? do
    capacity = Application.fetch_env!(:actuator, :queue_capacity)
    Repo.aggregate(from(j in Job, where: j.status == "queued"), :count) >= capacity
  end

  @doc "The PubSub topic every job change is also broadcast on, for the runs page."
  @spec all_topic() :: String.t()
  def all_topic, do: "runs"

  @doc "Most recent jobs across every transducer, newest first, with their versions."
  @spec all_recent(pos_integer) :: [Job.t()]
  def all_recent(limit \\ 200),
    do: Repo.all(from j in Job, order_by: [desc: j.id], limit: ^limit, preload: :version)

  @doc """
  The action in flight (PRD PR-13): the transition of the job's latest
  `action.request` without an `action.response` after it, or nil.
  """
  @spec in_flight_action(Job.t()) :: String.t() | nil
  def in_flight_action(%Job{status: "pending_approval", pending_transition: t})
      when is_binary(t),
      do: t

  def in_flight_action(%Job{id: id}) do
    id
    |> Journal.for_job()
    |> Enum.reduce(nil, fn
      %{topic: "action.request", event: %{"data" => %{"transition" => t}}}, _ -> t
      %{topic: "action.response"}, _ -> nil
      %{topic: "action.failed"}, _ -> nil
      _, acc -> acc
    end)
  end

  @doc "The callers who corroborated the relax the job is paused at, in order."
  @spec corroborations(Job.t()) :: [String.t()]
  def corroborations(%Job{} = job), do: Gate.corroborators(job)

  @doc "Most recent jobs for a transducer, newest first."
  @spec recent(Transducer.t(), pos_integer) :: [Job.t()]
  def recent(%Transducer{id: id}, limit \\ 50) do
    Repo.all(from j in Job, where: j.transducer_id == ^id, order_by: [desc: j.id], limit: ^limit)
  end

  @doc """
  Claims the oldest queued job, or `nil`. The claim is one conditional update,
  so two workers never take the same row; the loser reads again.
  """
  @spec claim() :: Job.t() | nil
  def claim do
    case Repo.one(from j in Job, where: j.status == "queued", order_by: j.id, limit: 1) do
      nil ->
        nil

      %Job{id: id} = job ->
        now = now()

        case Repo.update_all(
               from(j in Job, where: j.id == ^id and j.status == "queued"),
               set: [status: "running", started_at: now, updated_at: now]
             ) do
          {1, _} -> %{job | status: "running", started_at: now}
          {0, _} -> claim()
        end
    end
  end

  @doc "Claims and runs jobs until the queue is empty."
  @spec work() :: :ok
  def work do
    case claim() do
      nil ->
        :ok

      job ->
        run(job)
        work()
    end
  end

  @doc """
  Closes every job left `running` by a crash or restart (NFR-03). An
  interrupted run is never re-run forward, which could re-apply changes:
  it is set back from its snapshots and ends `reversed`, or `failed` when a
  set-back fails or there was nothing to set back. Returns the count.
  """
  @spec recover() :: non_neg_integer
  def recover do
    jobs =
      Repo.all(from j in Job, where: j.status in ["running", "pending_approval"], order_by: j.id)

    for job <- jobs do
      # If the journal is down the job still closes; finish/4 records why.
      try do
        Journal.record!(%{topic: "run.recovered", job_id: job.id, transducer: job.transducer})
      rescue
        Journal.WriteError -> :ok
      end

      result = %{"error" => "interrupted by restart"}
      {status, result} = settle(job, 500, result)
      finish(job, status, 500, result)
    end

    length(jobs)
  end

  @doc "Runs one claimed job to its end and records the outcome."
  @spec run(Job.t()) :: Job.t()
  def run(%Job{} = job) do
    me = self()

    journal = fn event ->
      Telemetry.journal(job, event)
      send(me, {:journal, job.id, event})
    end

    # The version the token was accepted on, whatever is deployed now (PRD
    # PR-19). A version that cannot be built any more closes the job failed
    # rather than leaving it running.
    {code, result} =
      try do
        v = Versions.get!(job.version_id)
        net = Versions.net(v)

        actions =
          Transducers.actions(v, net, %{
            job_id: job.id,
            transducer: job.transducer,
            label: v.label,
            # A relax gate gives up a little before the budget, so the run settles as rejected, not as expired.
            deadline: System.monotonic_time(:millisecond) + v.time_budget_ms - 500
          })

        execute(net, actions, v.entry_place, v.time_budget_ms, job, journal)
      rescue
        e -> {500, %{"error" => "cannot run version: " <> Exception.message(e)}}
      end

    flush(job.id)
    {status, result} = settle(job, code, result)
    finish(job, status, code, result)
  end

  defp execute(net, actions, entry, budget_ms, job, journal) do
    {:ok, pid} = ExCpn.Instance.start_link(net: net, actions: actions, journal: journal)

    try do
      :ok = ExCpn.Instance.put_token(pid, entry, job.token)
      marking = ExCpn.Instance.await_quiescent(pid, budget_ms)

      case ExCpn.Instance.state(pid) do
        :failed -> failure(job.id)
        _ -> {200, %{"marking" => marking}}
      end
    catch
      :exit, {:timeout, _} ->
        {504,
         %{"error" => "time budget of #{budget_ms} ms expired", "transition" => in_flight(job.id)}}
    after
      Process.unlink(pid)
      Process.exit(pid, :shutdown)
    end
  end

  # A run that did not complete is set back from its snapshots (PRD PR-04).
  defp settle(_job, code, result) when code in 200..299, do: {"contained", result}

  # A relax not approved within the budget (PRD PR-08): earlier changes are set back and the run is rejected.
  defp settle(job, 403, %{"gate" => _} = result) do
    case settle(job, 500, result) do
      {"reversed", result} -> {"rejected", result}
      {"failed", %{"left_in_effect" => _} = result} -> {"failed", result}
      {"failed", result} -> {"rejected", result}
    end
  end

  defp settle(job, _code, result) do
    case Snapshot.for_job(job.id) do
      [] ->
        {"failed", result}

      _ ->
        outcome = Reversal.reverse(job)
        result = Map.put(result, "reversed", outcome.reversed)

        result =
          case outcome.left_in_effect do
            [] -> result
            left -> Map.put(result, "left_in_effect", left)
          end

        # A set-back that cannot be journaled is refused like any action and
        # stands in left_in_effect; a journal failure here makes the run
        # failed, never silent.
        try do
          Journal.record!(%{
            topic: "run.reversal",
            job_id: job.id,
            transducer: job.transducer,
            data: %{"reversed" => outcome.reversed, "left_in_effect" => outcome.left_in_effect}
          })

          if outcome.left_in_effect == [], do: {"reversed", result}, else: {"failed", result}
        rescue
          e in Journal.WriteError ->
            {"failed", Map.put(result, "journal_error", Exception.message(e))}
        end
    end
  end

  # The last transition the instance fired; the one in flight is after it.
  defp in_flight(job_id, last \\ "unknown") do
    receive do
      {:journal, ^job_id, {:fired, transition, _, _}} -> in_flight(job_id, "after #{transition}")
      {:journal, ^job_id, _} -> in_flight(job_id, last)
    after
      0 -> last
    end
  end

  defp failure(job_id) do
    receive do
      {:journal, ^job_id, {:failed, transition, _binding, reason}} -> outcome(reason, transition)
    after
      0 -> {500, %{"error" => "failed without a journal entry"}}
    end
  end

  defp outcome({:http, status, body}, t), do: {status, %{"transition" => t, "response" => body}}

  defp outcome({:secret, name, _reason}, t),
    do: {500, %{"transition" => t, "error" => "secret #{name} cannot be resolved"}}

  defp outcome({:journal, message}, t),
    do: {500, %{"transition" => t, "error" => message}}

  defp outcome({:snapshot, inner}, t), do: outcome(inner, t)

  defp outcome({:gate, :expired, counts}, t),
    do:
      {403,
       %{
         "transition" => t,
         "error" => "relax not approved within the time budget",
         "gate" => Map.new(counts, fn {k, v} -> {to_string(k), v} end)
       }}

  defp outcome({:gate, :no_deadline}, t),
    do: {500, %{"transition" => t, "error" => "relax action built without a deadline"}}

  defp outcome({:scope, label}, t),
    do: {500, %{"transition" => t, "error" => "target does not carry policy label #{label}"}}

  defp outcome({:transport, %{reason: :timeout} = why}, t),
    do: {504, %{"transition" => t, "error" => inspect(why)}}

  defp outcome({:transport, why}, t), do: {502, %{"transition" => t, "error" => inspect(why)}}
  defp outcome(other, t), do: {500, %{"transition" => t, "error" => inspect(other)}}

  defp flush(job_id) do
    receive do
      {:journal, ^job_id, _} -> flush(job_id)
    after
      0 -> :ok
    end
  end

  # The terminal event is journaled first. If the journal itself cannot be
  # written, the job row still closes, as failed, so no run is left running.
  defp finish(%Job{} = job, status, code, result) do
    {status, code, result} =
      try do
        Journal.record!(%{
          topic: "run.terminal",
          job_id: job.id,
          transducer: job.transducer,
          data: %{"status" => status, "code" => code, "result" => result}
        })

        {status, code, result}
      rescue
        e in Journal.WriteError ->
          {"failed", 500, Map.put(result, "journal_error", Exception.message(e))}
      end

    job =
      job
      |> Ecto.Changeset.change(status: status, code: code, result: result, finished_at: now())
      |> Repo.update!()

    Telemetry.job(:finished, %{
      transducer: job.transducer,
      job_id: job.id,
      status: status,
      code: code
    })

    # With the journal down the version stays retiring; the next closing job retires it.
    try do
      _ = Versions.retire_if_quiescent(job.version_id)
    rescue
      Journal.WriteError -> :ok
    end

    broadcast(job)
  end

  defp broadcast(%Job{} = job) do
    Phoenix.PubSub.broadcast(Actuator.PubSub, topic(job.transducer), {:job, job.transducer, job})
    Phoenix.PubSub.broadcast(Actuator.PubSub, all_topic(), {:job, job.transducer, job})
    job
  end

  defp now, do: DateTime.utc_now(:second)
end
