defmodule Actuator.Jobs.Reversal do
  @moduledoc """
  Distributed configuration undo (PRD PR-04, D1). For each snapshot a job
  recorded, newest first, the operation that made the change is fired again
  with its body slots filled from the before-state, so the enforcement point
  is set back to what the snapshot read. Path and query slots come from the
  token that made the change. Nothing is retried.
  """

  alias Actuator.ApiSpecs.ApiSpec
  alias Actuator.Authoring.Template
  alias Actuator.Jobs.{Job, Snapshot}
  alias Actuator.Transducers.{Action, Binding, Telemetry}

  @type result :: %{reversed: [String.t()], left_in_effect: [map()]}

  @doc "Sets back every snapshot of the job, newest first. Returns what was reversed and what is still in effect."
  @spec reverse(Job.t()) :: result
  def reverse(%Job{id: job_id, transducer: name}) do
    outcome =
      job_id
      |> Snapshot.for_job()
      |> Enum.reduce(%{reversed: [], left_in_effect: []}, fn snapshot, acc ->
        case set_back(snapshot) do
          :ok ->
            Snapshot.mark(snapshot, :restored)
            %{acc | reversed: acc.reversed ++ [snapshot.transition]}

          {:error, why} ->
            Snapshot.mark(snapshot, {:error, why})

            %{
              acc
              | left_in_effect:
                  acc.left_in_effect ++
                    [
                      %{
                        "transition" => snapshot.transition,
                        "before" => snapshot.before,
                        "error" => why
                      }
                    ]
            }
        end
      end)

    Telemetry.reversed(%{
      transducer: name,
      transitions: length(outcome.reversed),
      left_in_effect: length(outcome.left_in_effect)
    })

    outcome
  end

  # ponytail: body slots are filled from the before-state by slot name; a declared mapping when a response does not mirror the request
  defp set_back(%Snapshot{api_spec: nil}), do: {:error, "the API spec no longer exists"}

  defp set_back(%Snapshot{api_spec: %ApiSpec{} = spec} = s) do
    with %{} = op <-
           ApiSpec.operation(spec, s.operation_id) ||
             {:error, "operation #{s.operation_id} is no longer in the spec"},
         template = Template.from_operation(spec.name, ApiSpec.document(spec), op),
         {:ok, request} <- fill_from_before(template, s),
         {:ok, status, body} <- Action.request(spec, op.method, request, timeout_ms: s.timeout_ms) do
      if status in 200..299,
        do: :ok,
        else: {:error, "set back answered #{status}: #{inspect(body)}"}
    else
      {:error, {:transport, why}} -> {:error, "set back failed: #{inspect(why)}"}
      {:error, {:secret, name, _}} -> {:error, "secret #{name} cannot be resolved"}
      {:error, why} when is_binary(why) -> {:error, why}
      {:error, why} -> {:error, inspect(why)}
    end
  end

  defp fill_from_before(%Template{slots: slots} = template, %Snapshot{} = s) do
    body_slots = for %Template.Slot{in: :body, name: n} <- slots, into: %{}, do: {n, n}
    bindings = Map.merge(Binding.slots_map(%Binding{slots: s.slots}), body_slots)
    # Body values come from the before-state only; the token never leaks into a set-back body.
    values = Map.merge(Map.drop(s.token, Map.keys(body_slots)), s.before)

    case Template.fill(template, bindings, values) do
      {:ok, request} -> {:ok, request}
      {:error, names} -> {:error, "before-state has no value for slot #{Enum.join(names, ", ")}"}
    end
  end
end
