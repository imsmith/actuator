defmodule Actuator.Jobs.Gate do
  @moduledoc """
  The relax gate (PRD PR-08, decision S7-6). A `relax` action waits here,
  after its snapshot and the scope check, until at least the version's
  `corroboration_n` callers with distinct credentials have corroborated and
  a principal holding `approve_relax` has approved that transition, or until
  the run's deadline. Every corroboration and approval wakes the wait; it
  also re-reads once a second. Signals belong to one transition of one run.
  """

  import Ecto.Query, only: [from: 2]

  alias Actuator.{Journal, Repo}
  alias Actuator.Jobs.{Corroboration, Job}
  alias Actuator.Transducers.Telemetry
  alias Actuator.Versions.Version

  @type counts :: %{
          transition: String.t() | nil,
          corroborations: non_neg_integer,
          required: pos_integer,
          approved_by: String.t() | nil
        }

  @doc "The PubSub topic a job's gate listens on."
  @spec topic(integer) :: String.t()
  def topic(job_id), do: "jobs:#{job_id}:gate"

  @doc "For the transition the run is paused at: distinct corroborating callers, the number the version requires, and the approver if any."
  @spec counts(Job.t()) :: counts
  def counts(%Job{id: id, version_id: vid, pending_transition: transition}) do
    required = Repo.one(from v in Version, where: v.id == ^vid, select: v.corroboration_n) || 2
    t = transition || ""

    %{
      transition: transition,
      corroborations:
        Repo.aggregate(
          from(c in Corroboration,
            where: c.job_id == ^id and c.transition == ^t and c.kind == "corroboration"
          ),
          :count
        ),
      required: required,
      approved_by:
        Repo.one(
          from c in Corroboration,
            where: c.job_id == ^id and c.transition == ^t and c.kind == "approval",
            order_by: c.id,
            limit: 1,
            select: c.name
        )
    }
  end

  @doc "The callers who corroborated the paused transition, in order."
  @spec corroborators(Job.t()) :: [String.t()]
  def corroborators(%Job{id: id, pending_transition: transition}) do
    t = transition || ""

    Repo.all(
      from c in Corroboration,
        where: c.job_id == ^id and c.transition == ^t and c.kind == "corroboration",
        order_by: c.id,
        select: c.name
    )
  end

  @doc "True when both conditions hold for the paused transition."
  @spec open?(Job.t()) :: boolean
  def open?(%Job{} = job) do
    %{corroborations: n, required: required, approved_by: by} = counts(job)
    n >= required and is_binary(by)
  end

  @doc """
  Pauses the run at `transition`: journals `run.pending_approval`, marks the
  job `pending_approval`, and waits until the gate is open or `deadline`
  (monotonic milliseconds) passes. On opening `run.gate_opened` is journaled
  and the job is `running` again.
  """
  @spec await(integer, integer, String.t()) :: :ok | {:error, {:gate, :expired, counts}}
  def await(job_id, deadline, transition) when is_integer(deadline) and is_binary(transition) do
    Phoenix.PubSub.subscribe(Actuator.PubSub, topic(job_id))
    job = Repo.get!(Job, job_id)
    counts = counts(%{job | pending_transition: transition})

    Journal.record!(%{
      topic: "run.pending_approval",
      job_id: job.id,
      transducer: job.transducer,
      data: %{
        "transition" => transition,
        "required" => counts.required,
        "corroborations" => counts.corroborations
      }
    })

    job = set(job, status: "pending_approval", pending_transition: transition)

    Telemetry.job(:approval_pending, %{
      transducer: job.transducer,
      job_id: job.id,
      transition: transition
    })

    loop(job, deadline)
  after
    Phoenix.PubSub.unsubscribe(Actuator.PubSub, topic(job_id))
  end

  defp loop(job, deadline) do
    job = Repo.get!(Job, job.id)

    if open?(job) do
      Journal.record!(%{
        topic: "run.gate_opened",
        job_id: job.id,
        transducer: job.transducer,
        data: Map.new(counts(job), fn {k, v} -> {to_string(k), v} end)
      })

      set(job, status: "running", pending_transition: nil)
      :ok
    else
      wait = deadline - System.monotonic_time(:millisecond)

      if wait <= 0 do
        {:error, {:gate, :expired, counts(job)}}
      else
        receive do
          :gate_changed -> loop(job, deadline)
        after
          min(wait, 1_000) -> loop(job, deadline)
        end
      end
    end
  end

  defp set(job, changes) do
    job = job |> Ecto.Changeset.change(changes) |> Repo.update!()
    msg = {:job, job.transducer, job}
    Phoenix.PubSub.broadcast(Actuator.PubSub, Actuator.Jobs.topic(job.transducer), msg)
    Phoenix.PubSub.broadcast(Actuator.PubSub, Actuator.Jobs.all_topic(), msg)
    job
  end

  @doc "Wakes the waiting action."
  @spec changed(integer) :: :ok
  def changed(job_id), do: Phoenix.PubSub.broadcast(Actuator.PubSub, topic(job_id), :gate_changed)
end
