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
