defmodule Actuator.Scenarios.Runner do
  @moduledoc """
  Evaluates one Gherkin scenario against the session's projection (PRD
  PR-16, PR-11): pure, no process, database or network. The step vocabulary
  is fixed (`vocabulary/0`); `ACTION` is an action name, `the first action`,
  `the last action` or `action N`. A `When the version runs` step runs the
  simulator with the responses the `Given` steps declared; the first action
  whose declared status is not 2xx is the one made to fail.
  """

  alias Actuator.Authoring.Session.Projection
  alias Actuator.Authoring.Simulate
  alias Actuator.Scenarios.Gherkin.{Scenario, Step}

  @type result :: %{
          name: String.t(),
          status: :passed | :failed,
          failed_step: Step.t() | nil,
          message: String.t() | nil,
          outcome: Simulate.result() | nil
        }

  @vocabulary [
    {~r/^a detection$/, :detection, "Given a detection (JSON doc string)"},
    {~r/^the detection has (\S+) (.+)$/, :detection_field, "Given the detection has FIELD VALUE"},
    {~r/^(\S+) (\S+) answers (\d{3})$/, :spec_answers,
     "Given SPEC OPERATION answers STATUS (optional JSON doc string body)"},
    {~r/^(.+) answers (\d{3})$/, :action_answers,
     "Given ACTION answers STATUS (optional JSON doc string body)"},
    {~r/^the relax gate is (open|closed)$/, :gate, "Given the relax gate is open|closed"},
    {~r/^the version runs$/, :runs, "When the version runs"},
    {~r/^every action fires$/, :every_fires, "Then every action fires"},
    {~r/^(.+) does not fire$/, :not_fires, "Then ACTION does not fire"},
    {~r/^(.+) sends (GET|PUT|POST|PATCH|DELETE) (\S+)$/, :sends, "Then ACTION sends METHOD PATH"},
    {~r/^the request of (.+) has (\S+) (.+)$/, :request_has,
     "Then the request of ACTION has FIELD VALUE"},
    {~r/^the run is not reversed$/, :not_reversed, "Then the run is not reversed"},
    {~r/^the run is (contained|succeeded|failed|reversed|rejected)$/, :outcome,
     "Then the run is contained|failed|reversed|rejected"},
    {~r/^every earlier action is set back$/, :earlier_set_back,
     "Then every earlier action is set back"},
    {~r/^nothing is set back$/, :nothing_set_back, "Then nothing is set back"},
    {~r/^(.+) is set back$/, :set_back, "Then ACTION is set back"},
    {~r/^(.+) fires$/, :fires, "Then ACTION fires"}
  ]

  @doc "The step patterns, for the Scenarios tab."
  @spec vocabulary() :: [String.t()]
  def vocabulary, do: Enum.map(@vocabulary, fn {_, _, text} -> text end)

  @doc "Runs the scenario's steps in order; the first failure ends it."
  @spec run(Scenario.t(), Projection.t()) :: result
  def run(%Scenario{name: name, steps: steps}, %Projection{} = p) do
    actions = Enum.map(p.templates, fn {a, t, _, _} -> {a.name, t} end)

    state = %{
      sample: p.sample,
      responses: %{},
      fail: nil,
      gate: :open,
      outcome: nil,
      p: p,
      actions: actions
    }

    steps
    |> Enum.reduce_while({:ok, state}, fn step, {:ok, state} ->
      case apply_step(step, state) do
        {:ok, state} -> {:cont, {:ok, state}}
        {:error, message} -> {:halt, {:error, step, message, state}}
      end
    end)
    |> case do
      {:ok, state} ->
        %{name: name, status: :passed, failed_step: nil, message: nil, outcome: state.outcome}

      {:error, step, message, state} ->
        %{
          name: name,
          status: :failed,
          failed_step: step,
          message: message,
          outcome: state.outcome
        }
    end
  end

  defp apply_step(%Step{text: text} = step, state) do
    case Enum.find_value(@vocabulary, fn {re, kind, _} ->
           case Regex.run(re, text, capture: :all_but_first) do
             nil -> nil
             captures -> {kind, captures}
           end
         end) do
      nil -> {:error, "no such step: #{text}"}
      {kind, captures} -> do_step(kind, captures, step, state)
    end
  end

  # --- Given

  defp do_step(:detection, [], %Step{docstring: doc}, state) do
    with {:ok, token} <- json(doc), do: {:ok, %{state | sample: token}}
  end

  defp do_step(:detection_field, [field, value], _step, state),
    do: {:ok, %{state | sample: Map.put(state.sample, field, value)}}

  # `action 2 answers 409` is an action; otherwise SPEC OPERATION must name an action's operation.
  defp do_step(:spec_answers, [spec, op, status], %Step{docstring: doc} = step, state) do
    case action("#{spec} #{op}", state) do
      {:ok, _} ->
        do_step(:action_answers, ["#{spec} #{op}", status], step, state)

      {:error, _} ->
        with {:ok, body} <- json(doc || "{}"),
             name when is_binary(name) <-
               failing_action(state, {spec, op}) || {:error, "no action on #{spec} #{op}"} do
          _ = name
          {:ok, declare(state, {spec, op}, String.to_integer(status), body)}
        end
    end
  end

  defp do_step(:action_answers, [action, status], %Step{docstring: doc}, state) do
    with {:ok, name} <- action(action, state),
         {:ok, body} <- json(doc || "{}") do
      {:ok, declare(state, name, String.to_integer(status), body)}
    end
  end

  # --- When

  defp do_step(:gate, ["open"], _step, state), do: {:ok, %{state | gate: :open}}
  defp do_step(:gate, ["closed"], _step, state), do: {:ok, %{state | gate: :closed}}

  defp do_step(:runs, [], _step, %{p: p} = state) do
    outcome =
      Simulate.run(p.net, p.templates, state.sample,
        responses: state.responses,
        fail: state.fail,
        gate: state.gate
      )

    {:ok, %{state | outcome: outcome}}
  end

  # --- Then

  @assertions ~w(every_fires fires not_fires sends request_has outcome not_reversed set_back earlier_set_back nothing_set_back)a

  defp do_step(kind, _captures, _step, %{outcome: nil}) when kind in @assertions,
    do: {:error, "the version has not run"}

  defp do_step(:every_fires, [], _step, state) do
    missing = for {name, _} <- state.actions, is_nil(fired(state, name)), do: name
    check(missing == [], "did not fire: #{Enum.join(missing, ", ")}", state)
  end

  defp do_step(:fires, [action], _step, state) do
    with {:ok, name} <- action(action, state),
         do: check(fired(state, name) != nil, "#{name} did not fire", state)
  end

  defp do_step(:not_fires, [action], _step, state) do
    with {:ok, name} <- action(action, state),
         do: check(fired(state, name) == nil, "#{name} fired", state)
  end

  defp do_step(:sends, [action, method, path], _step, state) do
    with {:ok, name} <- action(action, state), {:ok, req} <- request(state, name) do
      sent = "#{String.upcase(req.method)} #{req.path}"
      check(sent == "#{method} #{path}", "#{name} sent #{sent}", state)
    end
  end

  defp do_step(:request_has, [action, field, value], _step, state) do
    with {:ok, name} <- action(action, state), {:ok, req} <- request(state, name) do
      actual = Map.get(req.body || %{}, field) || Map.get(req.query || %{}, field)
      check(to_string(actual) == value, "#{name} has #{field} #{inspect(actual)}", state)
    end
  end

  # `succeeded` is the pre-S7 word for `contained`; catalog features written then still read.
  defp do_step(:outcome, [expected], _step, %{outcome: %{outcome: outcome}} = state) do
    expected = if expected == "succeeded", do: "contained", else: expected
    check(to_string(outcome) == expected, "the run is #{outcome}", state)
  end

  defp do_step(:not_reversed, [], %{} = _step, %{outcome: %{outcome: outcome}} = state),
    do: check(outcome != :reversed, "the run is reversed", state)

  defp do_step(:set_back, [action], _step, state) do
    with {:ok, name} <- action(action, state),
         do: check(name in state.outcome.reversed, "#{name} was not set back", state)
  end

  defp do_step(:earlier_set_back, [], _step, %{outcome: %{failed: nil}}),
    do: {:error, "the run did not fail"}

  defp do_step(:earlier_set_back, [], _step, %{outcome: o} = state) do
    earlier =
      o.fired
      |> Enum.take_while(&(&1.transition != o.failed))
      |> Enum.filter(&(&1.effect in ["tighten", "relax"]))
      |> Enum.map(& &1.transition)

    missing = earlier -- o.reversed
    check(missing == [], "not set back: #{Enum.join(missing, ", ")}", state)
  end

  defp do_step(:nothing_set_back, [], _step, %{outcome: o} = state),
    do: check(o.reversed == [], "set back: #{Enum.join(o.reversed, ", ")}", state)

  # --- helpers

  defp declare(state, key, status, body) do
    responses = Map.put(state.responses, key, {status, body})
    fail = state.fail || if status in 200..299, do: nil, else: failing_action(state, key)
    %{state | responses: responses, fail: fail}
  end

  defp failing_action(_state, name) when is_binary(name), do: name

  defp failing_action(state, {spec, op}) do
    Enum.find_value(state.actions, fn
      {name, %{spec: ^spec, operation: ^op}} -> name
      _ -> nil
    end)
  end

  defp check(true, _message, state), do: {:ok, state}
  defp check(false, message, _state), do: {:error, message}

  # A relax whose gate stayed closed sent nothing: it did not fire.
  defp fired(%{outcome: %{fired: fired}}, name),
    do: Enum.find(fired, &(&1.transition == name and &1.gate != :closed))

  defp request(state, name) do
    case fired(state, name) do
      %{request: %{} = req} -> {:ok, req}
      %{} -> {:error, "#{name} has no rendered request"}
      nil -> {:error, "#{name} did not fire"}
    end
  end

  defp action("the first action", %{actions: [{name, _} | _]}), do: {:ok, name}

  defp action("the last action", %{actions: [_ | _] = actions}),
    do: {:ok, actions |> List.last() |> elem(0)}

  defp action("action " <> rest, state) do
    case Integer.parse(rest) do
      {n, ""} when n >= 1 and n <= length(state.actions) ->
        {:ok, state.actions |> Enum.at(n - 1) |> elem(0)}

      {_, ""} ->
        {:error, "no action #{rest}"}

      _ ->
        action(rest, state)
    end
  end

  defp action(name, state) do
    if List.keymember?(state.actions, name, 0),
      do: {:ok, name},
      else: {:error, "no action named #{name}"}
  end

  defp json(nil), do: {:error, "not JSON: a doc string is required"}

  defp json(text) do
    case Jason.decode(text) do
      {:ok, %{} = map} -> {:ok, map}
      {:ok, _} -> {:error, "not JSON: an object is required"}
      {:error, e} -> {:error, "not JSON: #{Exception.message(e)}"}
    end
  end
end
