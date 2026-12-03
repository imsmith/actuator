defmodule Actuator do
  @moduledoc """
  Actuator turns HTTPS requests into changes on third-party APIs, driven by
  Coloured Petri Net action models.

  Contexts:

    * `Actuator.Transducers` - definitions, running instances, bindings
    * `Actuator.ApiSpecs` - stored OpenAPI 3 documents the actions call

  Two deployables (PRD NFR-04) are built from this one application: the
  `actuator` release runs the listener, the jobs and the channel server
  (`role/0` is `:runtime`); the `authoring` release runs the authoring
  session and the channel client (`:authoring`). Dev and test run `:both`.
  """

  @type role :: :runtime | :authoring | :both

  @doc "This node's role, from `config :actuator, :role`."
  @spec role() :: role
  def role, do: Application.get_env(:actuator, :role, :both)
end
