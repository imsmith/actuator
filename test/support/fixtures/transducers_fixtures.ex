defmodule Actuator.TransducersFixtures do
  @moduledoc "Test fixtures for `Actuator.Transducers`."

  @source """
  cpn-spec 1.0
  place inbox -type m:request
  place done  -type m:request
  transition handle {
    in  {inbox r}
    out {done $r}
  }
  """

  @spec valid_source() :: String.t()
  def valid_source, do: @source

  @doc "A second net, different from `valid_source/0`, for a new version."
  @spec other_source() :: String.t()
  def other_source do
    """
    cpn-spec 1.0
    place inbox -type m:request
    place mid   -type m:request
    place done  -type m:request
    transition handle {
      in  {inbox r}
      out {mid $r}
    }
    transition finish {
      in  {mid r}
      out {done $r}
    }
    """
  end

  @doc "Draft attrs that satisfy the approval gates (PRD PR-11): a passing dry run and scenario records."
  @spec verified(map) :: map
  def verified(attrs \\ %{}) do
    Map.merge(
      %{
        dry_run: "passed yes\n",
        scenarios: "Feature: fixture\n  Scenario: fixture\n    When the version runs\n",
        scenario_results: "scenario fixture passed {}\n"
      },
      attrs
    )
  end

  @doc "Issues a caller credential for the transducer and returns the token."
  @spec caller_token(Actuator.Transducers.Transducer.t(), String.t()) :: String.t()
  def caller_token(transducer, name \\ "caller") do
    {:ok, token, _} = Actuator.Callers.issue(transducer, name)
    token
  end

  @doc "A before-state that carries the version's policy label (PRD PR-06), as a target in scope would."
  @spec labelled(map, Actuator.Versions.Version.t()) :: map
  def labelled(before, %Actuator.Versions.Version{label: label}),
    do: Map.put(before, "labels", [label])

  @spec transducer_fixture(map) :: Actuator.Transducers.Transducer.t()
  def transducer_fixture(attrs \\ %{}) do
    {:ok, transducer} =
      attrs
      |> Enum.into(%{
        name: "t-#{System.unique_integer([:positive])}",
        source: @source,
        entry_place: "inbox"
      })
      |> Actuator.Transducers.create_transducer()

    transducer
  end
end
