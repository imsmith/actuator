defmodule Actuator.Authoring.Simulate do
  @moduledoc """
  Runs the generated net on a sample trigger token and renders the request
  each fired action would send (PRD PR-01, §1.4). Nothing is sent.
  """

  alias Actuator.Authoring.{Derive, Template}
  alias Actuator.Authoring.Document.Action
  alias ExCpn.{Marking, Net}

  defmodule Step do
    @moduledoc "One firing in the simulated run."
    defstruct transition: nil, snapshot: nil, request: nil, reversal: nil, unfilled: []

    @type t :: %__MODULE__{
            transition: String.t(),
            snapshot: Template.request() | nil,
            request: Template.request() | nil,
            reversal: Template.request() | nil,
            unfilled: [String.t()]
          }
  end

  @type result :: %{fired: [Step.t()], marking: Marking.marking()}

  @doc "Puts `sample` on `inbox`, runs to quiescence, renders each fired action's request."
  @spec run(Net.t(), [Derive.resolved()], map()) :: result
  def run(%Net{} = net, resolved, sample) do
    by_name = Map.new(resolved, fn {%Action{name: n}, t, b, s} -> {n, {t, b, s}} end)
    marking = Marking.put(Marking.initial(net), "inbox", sample)
    step(net, marking, by_name, nil, [])
  end

  defp step(net, marking, by_name, last, fired) do
    case Marking.enabled(net, marking, after: last) do
      [{t, binding} | _] ->
        consumed = binding |> Map.values() |> List.first() || %{}
        next = Marking.fire(t, marking, binding)
        step(net, next, by_name, t.name, [render(t.name, by_name[t.name], consumed) | fired])

      [] ->
        %{fired: Enum.reverse(fired), marking: marking}
    end
  end

  defp render(name, nil, _token), do: %Step{transition: name}
  defp render(name, {nil, _bindings, _snap}, _token), do: %Step{transition: name}

  defp render(name, {%Template{} = template, bindings, snap}, token) do
    step =
      case Template.fill(template, bindings, token) do
        {:ok, request} -> %Step{transition: name, request: request}
        {:error, unfilled} -> %Step{transition: name, unfilled: unfilled}
      end

    case snap do
      nil ->
        step

      %Template{} ->
        %{
          step
          | snapshot: fill_or_nil(snap, bindings, token),
            reversal: reversal(template, bindings, snap, token)
        }
    end
  end

  defp fill_or_nil(template, bindings, token) do
    case Template.fill(template, bindings, token) do
      {:ok, request} -> request
      {:error, _} -> nil
    end
  end

  # ponytail: the stand-in before-state is a sample built from the snapshot operation's response schema, or the slot names when it has none
  defp reversal(%Template{slots: slots} = template, bindings, %Template{} = snap, token) do
    body_names = for %Template.Slot{in: :body, name: n} <- slots, do: n
    change = fill_or_nil(template, bindings, token)
    changed = (change && change.body) || %{}

    before =
      Map.new(body_names, fn n ->
        {n, Map.get(stand_in(snap, changed), n, "<#{n} from snapshot>")}
      end)

    {bindings, values} = Actuator.Jobs.Reversal.before_bindings(template, bindings, token, before)
    fill_or_nil(template, bindings, values)
  end

  defp stand_in(%Template{response: %{"properties" => props}}, changed) when is_map(props) do
    Map.new(props, fn {k, schema} -> {k, sample_value(k, schema, changed[k])} end)
  end

  defp stand_in(_, _changed), do: %{}

  defp sample_value(k, %{"enum" => enums}, changed) when is_list(enums),
    do: Enum.find(enums, List.first(enums) || "example-#{k}", &(&1 != changed))

  defp sample_value(k, _, _), do: "example-#{k}"
end
