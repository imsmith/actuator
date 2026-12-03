defmodule Actuator.DoctestTest do
  use ExUnit.Case, async: true

  alias Actuator.ApiSpecs.ApiSpec
  alias Actuator.Transducers.{Binding, ListenerSpec, Transducer}

  doctest ApiSpec
  doctest Binding
  doctest ListenerSpec
  doctest Transducer
end
