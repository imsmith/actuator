defmodule Actuator.Authoring.DryRun do
  @moduledoc """
  The recorded dry run (PRD PR-11): the nominal simulated run plus one
  failure preview per change action, as the session computes it on every
  edit and as the version stores it when accepted. `encode/1` is the Tcl
  record written as `dry-run.tcl`; `decode/1` reads back what the approval
  gate needs.
  """

  alias Actuator.Authoring.Session.Projection
  alias Actuator.Authoring.Simulate

  @type t :: %{
          passed?: boolean,
          nominal: Simulate.result() | nil,
          previews: %{String.t() => Simulate.result()},
          reasons: [String.t()]
        }

  @doc "Runs the projection nominally and once per change action made to fail."
  @spec record(Projection.t()) :: t
  def record(%Projection{net: nil}),
    do: %{passed?: false, nominal: nil, previews: %{}, reasons: ["the net does not parse"]}

  def record(%Projection{net: net, templates: templates, sample: sample}) do
    nominal = Simulate.run(net, templates, sample)

    changes =
      for {%{name: name, effect: effect}, _, _, _} <- templates,
          effect in ["tighten", "relax"],
          do: name

    previews = Map.new(changes, &{&1, Simulate.run(net, templates, sample, fail: &1)})

    # A relax waits at the gate (PRD PR-08): the preview of it never opening.
    previews =
      if Enum.any?(templates, fn {a, _, _, _} -> a.effect == "relax" end),
        do: Map.put(previews, "gate closed", Simulate.run(net, templates, sample, gate: :closed)),
        else: previews

    reasons =
      for %Simulate.Step{transition: t, unfilled: slots} <- nominal.fired,
          slot <- slots,
          do: "action #{t}: slot #{slot} is unbound"

    %{
      passed?: nominal.outcome == :contained and reasons == [],
      nominal: nominal,
      previews: previews,
      reasons: reasons
    }
  end

  @doc "The Tcl record: `passed`, one `fired` per step, one `preview` per change action, `reason` lines."
  @spec encode(t) :: String.t()
  def encode(%{passed?: passed?, nominal: nominal, previews: previews, reasons: reasons}) do
    fired =
      for %Simulate.Step{} = s <- (nominal && nominal.fired) || [] do
        method = (s.request && String.upcase(s.request.method)) || "-"
        path = (s.request && s.request.path) || "-"
        "fired #{word(s.transition)} #{word(method)} #{word(path)} #{s.status || "-"}\n"
      end

    preview_lines =
      previews
      |> Enum.sort()
      |> Enum.map(fn {name, r} ->
        "preview #{word(name)} reversed #{list(r.reversed)} left #{list(r.left_in_effect)}\n"
      end)

    reason_lines = Enum.map(reasons, &"reason {#{&1}}\n")

    Enum.join([
      "passed #{if passed?, do: "yes", else: "no"}\n" | fired ++ preview_lines ++ reason_lines
    ])
  end

  @doc "Reads a record back; only `passed` is needed by the gates."
  @spec decode(String.t() | nil) :: {:ok, %{passed?: boolean}} | {:error, String.t()}
  def decode(nil), do: {:error, "no dry run"}

  def decode(text) when is_binary(text) do
    with {:ok, commands} <- ExCpn.Tcl.commands(text),
         [[_, value] | _] <-
           Enum.filter(commands, &(List.first(&1.words) == "passed")) |> Enum.map(& &1.words) do
      {:ok, %{passed?: value == "yes"}}
    else
      [] -> {:error, "no passed line"}
      {:error, {line, msg}} -> {:error, "line #{line}: #{msg}"}
      _ -> {:error, "malformed passed line"}
    end
  end

  defp word(s), do: Actuator.Artifacts.word(to_string(s))
  defp list(names), do: "{" <> Enum.map_join(names, " ", &word/1) <> "}"
end
