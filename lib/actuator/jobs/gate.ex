defmodule Actuator.Jobs.Gate do
  @moduledoc """
  The relax gate (PRD PR-08, decision S7-6). A `relax` action waits here,
  after its snapshot and the scope check, until at least `corroboration_n`
  callers with distinct credentials have corroborated and a principal
  holding `approve_relax` has approved, or until the run's deadline. The
  wait is driven by PubSub: every corroboration and approval wakes it.
  """

  import Ecto.Query, only: [from: 2]

  alias Actuator.{Journal, Repo}
  alias Actuator.Jobs.{Corroboration, Job}
  alias Actuator.Transducers.{Telemetry, Transducer}

  @type counts :: %{
          corroborations: non_neg_integer,
          required: pos_integer,
          approved_by: String.t() | nil
        }

  @doc "The PubSub topic a job's gate listens on."
  @spec topic(integer) :: String.t()
  def topic(job_id), do: "jobs:#{job_id}:gate"

  @doc "Distinct corroborating callers, the number required, and the approver if any."
  @spec counts(Job.t()) :: counts
  def counts(%Job{id: id, transducer_id: tid} = job) do
    required =
      Repo.one(from t in Transducer, where: t.id == ^tid, select: t.corroboration_n) || 2

    %{
      corroborations: Repo.aggregate(from(c in Corroboration, where: c.job_id == ^id), :count),
      required: required,
      approved_by: job.relax_approved_by
    }
  end

  @doc "True when both conditions hold."
  @spec open?(Job.t()) :: boolean
  def open?(%Job{} = job) do
    %{corroborations: n, required: required, approved_by: by} = counts(job)
    n >= required and is_binary(by)
  end

  @doc """
  Pauses the run: marks the job `pending_approval`, journals it, and waits
  until the gate is open or `deadline` (monotonic milliseconds) passes. On
  opening the job is `running` again and `run.gate_opened` is journaled.
  """
  @spec await(integer, integer) :: :ok | {:error, {:gate, :expired, counts}}
  def await(job_id, deadline) do
    Phoenix.PubSub.subscribe(Actuator.PubSub, topic(job_id))
    job = Repo.get!(Job, job_id)
    counts = counts(job)

    job = set_status(job, "pending_approval")

    Journal.record!(%{
      topic: "run.pending_approval",
      job_id: job.id,
      transducer: job.transducer,
      data: %{"required" => counts.required, "corroborations" => counts.corroborations}
    })

    Telemetry.job(:approval_pending, %{transducer: job.transducer})
    loop(job, deadline)
  after
    Phoenix.PubSub.unsubscribe(Actuator.PubSub, topic(job_id))
  end

  defp loop(job, deadline) do
    job = Repo.get!(Job, job.id)

    if open?(job) do
      job = set_status(job, "running")

      Journal.record!(%{
        topic: "run.gate_opened",
        job_id: job.id,
        transducer: job.transducer,
        data: Map.new(counts(job), fn {k, v} -> {to_string(k), v} end)
      })

      :ok
    else
      wait = deadline - System.monotonic_time(:millisecond)

      if wait <= 0 do
        {:error, {:gate, :expired, counts(job)}}
      else
        # Woken by every corroboration and approval; re-read once a second
        # anyway, so a change recorded on another node is not missed.
        receive do
          :gate_changed -> loop(job, deadline)
        after
          min(wait, 1_000) -> loop(job, deadline)
        end
      end
    end
  end

  defp set_status(job, status) do
    job = job |> Ecto.Changeset.change(status: status) |> Repo.update!()

    msg = {:job, job.transducer, job}
    Phoenix.PubSub.broadcast(Actuator.PubSub, Actuator.Jobs.topic(job.transducer), msg)
    Phoenix.PubSub.broadcast(Actuator.PubSub, Actuator.Jobs.all_topic(), msg)

    job
  end

  @doc "Wakes the waiting action."
  @spec changed(integer) :: :ok
  def changed(job_id), do: Phoenix.PubSub.broadcast(Actuator.PubSub, topic(job_id), :gate_changed)
end
