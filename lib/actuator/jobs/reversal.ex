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

  @doc """
  Sets back every snapshot of the job, newest first. Returns what was
  reversed and what is still in effect. `opts`: `:kind` — `:reversal` (the
  default, a run that did not complete) or `:restoration` (PRD PR-05, a
  principal undoing a contained run); set-back requests are journaled with
  the kind.
  """
  @spec reverse(Job.t(), keyword) :: result
  def reverse(%Job{id: job_id, transducer: name}, opts \\ []) do
    kind = Keyword.get(opts, :kind, :reversal)

    outcome =
      job_id
      |> Snapshot.for_job()
      |> Enum.reject(& &1.restored_at)
      |> Enum.reduce(%{reversed: [], left_in_effect: []}, fn snapshot, acc ->
        case set_back(snapshot, name, kind) do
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
      job_id: job_id,
      transducer: name,
      transitions: length(outcome.reversed),
      left_in_effect: length(outcome.left_in_effect)
    })

    outcome
  end

  # ponytail: body slots are filled from the before-state by slot name; a declared mapping when a response does not mirror the request
  defp set_back(%Snapshot{api_spec: nil}, _name, _kind),
    do: {:error, "the API spec no longer exists"}

  defp set_back(%Snapshot{api_spec: %ApiSpec{} = spec} = s, name, kind) do
    with %{} = op <-
           ApiSpec.operation(spec, s.operation_id) ||
             {:error, "operation #{s.operation_id} is no longer in the spec"},
         template = Template.from_operation(spec.name, ApiSpec.document(spec), op),
         :ok <- body_slots_present(template, ApiSpec.document(spec), op),
         {:ok, request} <- fill_from_before(template, s),
         {:ok, status, body} <-
           Action.request(spec, op.method, request,
             timeout_ms: s.timeout_ms,
             journal: %{
               job_id: s.job_id,
               transducer: name,
               transition: s.transition,
               reversal: true,
               restoration: kind == :restoration
             }
           ) do
      if status in 200..299,
        do: :ok,
        else: {:error, "set back answered #{status}: #{inspect(body)}"}
    else
      {:error, {:transport, why}} -> {:error, "set back failed: #{inspect(why)}"}
      {:error, {:secret, name, _}} -> {:error, "secret #{name} cannot be resolved"}
      {:error, {:journal, why}} -> {:error, why}
      {:error, why} when is_binary(why) -> {:error, why}
      {:error, why} -> {:error, inspect(why)}
    end
  end

  # An operation that takes a body but declares no required fields gives a
  # template with no body slots; a set-back would send `{}` and prove nothing.
  defp body_slots_present(%Template{slots: slots}, document, op) do
    has_body? = get_in(document, ["paths", op.path, op.method, "requestBody"]) != nil
    body_slots = Enum.count(slots, &(&1.in == :body))

    if has_body? and body_slots == 0,
      do: {:error, "operation #{op.id} has no body slots to set back"},
      else: :ok
  end

  @doc """
  Bindings and values for a set-back: path and query slots fill from the
  token, body slots from the before-state only, under a `before.` prefix so
  the two name spaces never collide. Shared with the authoring simulation.
  """
  @spec before_bindings(Template.t(), map(), map(), map()) :: {map(), map()}
  def before_bindings(%Template{slots: slots}, slot_bindings, token, before) do
    body_names = for %Template.Slot{in: :body, name: n} <- slots, do: n
    bindings = Map.merge(slot_bindings, Map.new(body_names, &{&1, "before." <> &1}))

    before_values =
      body_names
      |> Map.new(&{"before." <> &1, Map.get(before, &1)})
      |> Map.reject(fn {_, v} -> is_nil(v) end)

    {bindings, Map.merge(token, before_values)}
  end

  defp fill_from_before(%Template{} = template, %Snapshot{} = s) do
    {bindings, values} =
      before_bindings(template, Binding.slots_map(%Binding{slots: s.slots}), s.token, s.before)

    case Template.fill(template, bindings, values) do
      {:ok, request} -> {:ok, request}
      {:error, names} -> {:error, "before-state has no value for slot #{Enum.join(names, ", ")}"}
    end
  end
end
