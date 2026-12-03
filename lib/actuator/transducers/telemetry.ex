defmodule Actuator.Transducers.Telemetry do
  @moduledoc """
  `:telemetry` events for transducers.

  | Event | Measurements | Metadata |
  |---|---|---|
  | `[:actuator, :transducer, :fired]` | `%{count: 1}` | `%{transducer, transition}` |
  | `[:actuator, :transducer, :failed]` | `%{count: 1}` | `%{transducer, transition, reason}` |
  | `[:actuator, :listener, :accepted]` | `%{count: 1}` | `%{transducer, place}` |
  | `[:actuator, :listener, :rejected]` | `%{count: 1}` | `%{transducer, reason}` |
  | `[:actuator, :listener, :duplicate]` | `%{count: 1}` | `%{transducer, place}` |
  | `[:actuator, :job, :finished]` | `%{count: 1}` | `%{transducer, status, code}` |
  | `[:actuator, :job, :restored]` | `%{count: 1}` | `%{transducer, by}` |
  | `[:actuator, :job, :approval_pending]` | `%{count: 1}` | `%{transducer}` |
  | `[:actuator, :version, :deployed]` | `%{count: 1}` | `%{transducer}` |
  """

  @doc "Emits the event for an `ExCpn.Instance` journal entry."
  @spec journal(String.t(), ExCpn.Instance.event()) :: :ok
  def journal(name, {:fired, transition, _binding, _marking}) do
    :telemetry.execute([:actuator, :transducer, :fired], %{count: 1}, %{
      transducer: name,
      transition: transition
    })
  end

  def journal(name, {:failed, transition, _binding, reason}) do
    :telemetry.execute([:actuator, :transducer, :failed], %{count: 1}, %{
      transducer: name,
      transition: transition,
      reason: reason
    })
  end

  @doc "Emits the reversal outcome of a job: how many actions were set back and how many are still in effect."
  @spec reversed(map) :: :ok
  def reversed(metadata) do
    :telemetry.execute([:actuator, :transducer, :reversed], %{count: 1}, metadata)
  end

  @doc "Emits a version deployment."
  @spec deployed(map) :: :ok
  def deployed(metadata),
    do: :telemetry.execute([:actuator, :version, :deployed], %{count: 1}, metadata)

  @doc "Emits a containment confirmation."
  @spec confirmed(map) :: :ok
  def confirmed(metadata),
    do: :telemetry.execute([:actuator, :transducer, :confirmed], %{count: 1}, metadata)

  @doc "Emits a listener outcome. Metadata carries `:transducer` plus `:place` or `:reason`."
  @spec listener(:accepted | :rejected | :duplicate, map) :: :ok
  def listener(outcome, metadata) when outcome in [:accepted, :rejected, :duplicate] do
    :telemetry.execute([:actuator, :listener, outcome], %{count: 1}, metadata)
  end

  @doc "Emits a restoration (PRD PR-05). Metadata carries `:transducer`, `:by`."
  @spec restored(map) :: :ok
  def restored(metadata),
    do: :telemetry.execute([:actuator, :job, :restored], %{count: 1}, metadata)

  @doc "Emits a job outcome. Metadata carries `:transducer`, `:status`, and `:code`."
  @spec job(:finished | :approval_pending, map) :: :ok
  def job(outcome, metadata) when outcome in [:finished, :approval_pending] do
    :telemetry.execute([:actuator, :job, outcome], %{count: 1}, metadata)
  end
end
