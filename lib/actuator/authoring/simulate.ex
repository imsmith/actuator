defmodule Actuator.Authoring.Simulate do
  @moduledoc """
  Runs the generated net on a sample trigger token and renders the request
  each fired action would send (PRD PR-01, §1.4). Nothing is sent. With
  `opts`, this is the dry run (PR-11): each operation answers from a declared
  response or a stand-in, one action can be made to fail, and the result
  carries the outcome and the reversal path by the runtime's own rules
  (`Actuator.Jobs`): a refusal of a change is not set back, the changes
  completed before it are, newest first, and a change without a usable
  reversal is left in effect.
  """

  alias Actuator.Authoring.{Derive, Template}
  alias Actuator.Authoring.Document.Action
  alias ExCpn.{Marking, Net}

  defmodule Step do
    @moduledoc "One firing in the simulated run."
    defstruct transition: nil,
              snapshot: nil,
              request: nil,
              reversal: nil,
              unfilled: [],
              status: nil,
              response: nil,
              effect: "observe",
              gate: nil

    @type t :: %__MODULE__{
            transition: String.t(),
            snapshot: Template.request() | nil,
            request: Template.request() | nil,
            reversal: Template.request() | nil,
            unfilled: [String.t()],
            status: integer | nil,
            response: map | nil,
            effect: String.t(),
            gate: nil | :open | :closed
          }
  end

  @type outcome :: :contained | :failed | :reversed | :rejected

  @type result :: %{
          fired: [Step.t()],
          marking: Marking.marking(),
          outcome: outcome,
          failed: String.t() | nil,
          reversed: [String.t()],
          left_in_effect: [String.t()]
        }

  @type opts :: [
          responses: %{({String.t(), String.t()} | String.t()) => {integer, map}},
          fail: String.t() | nil,
          gate: :open | :closed
        ]

  @doc """
  Puts `sample` on `inbox`, runs to quiescence or to the first failure,
  renders each fired action's request. `opts[:responses]` declares
  `{spec, operation} => {status, body}` for every action on that operation,
  or `action_name => {status, body}` for one action; `opts[:fail]` names an
  action whose operation answers `409` unless a response is declared for it;
  `opts[:gate]` is `:open` (default) or `:closed`: a `relax` step waits for
  corroboration and approval (PRD PR-08), and a closed gate expires it, so
  nothing is sent, earlier changes are set back and the run is `rejected`.
  """
  @spec run(Net.t(), [Derive.resolved()], map(), opts) :: result
  def run(%Net{} = net, resolved, sample, opts \\ []) do
    by_name = Map.new(resolved, fn {%Action{} = a, t, b, s} -> {a.name, {a, t, b, s}} end)
    marking = Marking.put(Marking.initial(net), "inbox", sample)

    ctx = %{
      responses: Keyword.get(opts, :responses, %{}),
      fail: Keyword.get(opts, :fail),
      gate: Keyword.get(opts, :gate, :open)
    }

    step(net, marking, by_name, nil, [], ctx)
  end

  # ponytail: a flat cap on firings; an authored net with a cycle ends failed instead of never ending
  @max_firings 200

  defp step(_net, marking, _by_name, _last, fired, _ctx) when length(fired) >= @max_firings,
    do: finish(fired, marking, :failed, "cycle")

  defp step(net, marking, by_name, last, fired, ctx) do
    case Marking.enabled(net, marking, after: last) do
      [{t, binding} | _] ->
        consumed = binding |> Map.values() |> List.first() || %{}
        step = t.name |> render(by_name[t.name], consumed) |> answer(by_name[t.name], ctx)
        fired = [step | fired]

        if ok?(step),
          do: step(net, Marking.fire(t, marking, binding), by_name, t.name, fired, ctx),
          else: settle(fired, marking, step)

      [] ->
        finish(fired, marking, :contained, nil)
    end
  end

  defp ok?(%Step{unfilled: [_ | _]}), do: false
  defp ok?(%Step{status: status}), do: status in 200..299

  # The runtime's rule: completed changes before the failure are set back,
  # newest first; one without a reversal stays in effect; nothing done means failed.
  defp settle([failed | earlier], marking, step) do
    # A refusal (4xx) of a change is not set back; a 5xx after its snapshot is,
    # like the runtime. An expired gate sent nothing.
    own =
      if failed.effect in ["tighten", "relax"] and failed.unfilled == [] and
           failed.status not in 400..499 and failed.gate != :closed,
         do: [failed],
         else: []

    changes = own ++ Enum.filter(earlier, &(&1.effect in ["tighten", "relax"]))
    reversed = for %Step{reversal: r, transition: n} <- changes, not is_nil(r), do: n
    left = for %Step{reversal: nil, transition: n} <- changes, do: n

    outcome =
      cond do
        step.unfilled != [] and changes == [] -> :failed
        left != [] -> :failed
        step.gate == :closed -> :rejected
        reversed == [] -> :failed
        true -> :reversed
      end

    %{
      finish([failed | earlier], marking, outcome, failed.transition)
      | reversed: reversed,
        left_in_effect: left
    }
  end

  defp finish(fired, marking, outcome, failed) do
    %{
      fired: Enum.reverse(fired),
      marking: marking,
      outcome: outcome,
      failed: failed,
      reversed: [],
      left_in_effect: []
    }
  end

  # Nothing is sent: the operation answers from a declared response, the failure injection, or a stand-in.
  defp answer(%Step{} = step, nil, _ctx), do: %{step | status: 200, response: %{}}

  # A relax waits at the gate (PRD PR-08); closed, it expires and sends nothing.
  defp answer(%Step{effect: "relax"} = step, _resolved, %{gate: :closed}),
    do: %{
      step
      | status: 403,
        gate: :closed,
        response: %{"error" => "relax not approved within the time budget"}
    }

  defp answer(%Step{effect: "relax"} = step, resolved, ctx),
    do:
      answer(%{step | gate: :open, effect: "relax-open"}, resolved, ctx)
      |> Map.put(:effect, "relax")

  defp answer(%Step{} = step, {%Action{name: name}, template, _b, _s}, ctx) do
    key = template && {template.spec, template.operation}

    {status, body} =
      case {Map.get(ctx.responses, name) || Map.get(ctx.responses, key), ctx.fail == name} do
        {{status, body}, _} -> {status, body}
        {nil, true} -> {409, %{"error" => "refused"}}
        {nil, false} -> {200, stand_in_response(template)}
      end

    %{step | status: status, response: body}
  end

  defp stand_in_response(%Template{response: %{"properties" => props}}) when is_map(props),
    do: Map.new(props, fn {k, schema} -> {k, sample_value(k, schema, nil)} end)

  defp stand_in_response(_), do: %{}

  defp render(name, nil, _token), do: %Step{transition: name}

  defp render(name, {%Action{effect: effect}, nil, _bindings, _snap}, _token),
    do: %Step{transition: name, effect: effect}

  defp render(name, {%Action{effect: effect}, %Template{} = template, bindings, snap}, token) do
    step =
      case Template.fill(template, bindings, token) do
        {:ok, request} -> %Step{transition: name, request: request, effect: effect}
        {:error, unfilled} -> %Step{transition: name, unfilled: unfilled, effect: effect}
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
