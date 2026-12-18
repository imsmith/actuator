defmodule Actuator.Transducers.Telemetry do
  @moduledoc "Operational signals emitted as Comn events. Measurement conversion belongs to a subscriber."
  alias Actuator.Events

  def journal(job, {:fired, transition, _binding, _marking}) do
    Events.signal("transducer.fired", %{
      transducer: job.transducer,
      job_id: job.id,
      transition: transition
    })
  end

  def journal(job, {:failed, transition, _binding, reason}) do
    Events.signal("transducer.failed", %{
      transducer: job.transducer,
      job_id: job.id,
      transition: transition,
      reason: failure(reason)
    })
  end

  # The journal carries the response. Don't put raw transport errors or credentials in signals.
  defp failure({:http, code, _}), do: %{kind: :http, code: code}

  defp failure(reason)
       when is_tuple(reason) and tuple_size(reason) > 0 and is_atom(elem(reason, 0)),
       do: elem(reason, 0)

  defp failure(reason) when is_atom(reason), do: reason
  defp failure(_), do: :unknown

  def reversed(data), do: Events.signal("transducer.reversed", data)
  def confirmed(data), do: Events.signal("transducer.confirmed", data)
  def listener(outcome, data), do: Events.signal("listener.#{outcome}", data)
  def restored(data), do: Events.signal("job.restored", data)
  def job(outcome, data), do: Events.signal("job.#{outcome}", data)
end
