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
    defstruct transition: nil, request: nil, unfilled: []

    @type t :: %__MODULE__{
            transition: String.t(),
            request: Template.request() | nil,
            unfilled: [String.t()]
          }
  end

  @type result :: %{fired: [Step.t()], marking: Marking.marking()}

  @doc "Puts `sample` on `inbox`, runs to quiescence, renders each fired action's request."
  @spec run(Net.t(), [Derive.resolved()], map()) :: result
  def run(%Net{} = net, resolved, sample) do
    by_name = Map.new(resolved, fn {%Action{name: n}, t, b} -> {n, {t, b}} end)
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
  defp render(name, {nil, _bindings}, _token), do: %Step{transition: name}

  defp render(name, {%Template{} = template, bindings}, token) do
    case Template.fill(template, bindings, token) do
      {:ok, request} -> %Step{transition: name, request: request}
      {:error, unfilled} -> %Step{transition: name, unfilled: unfilled}
    end
  end
end
