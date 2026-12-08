defmodule Actuator.Authoring.Defaults do
  @moduledoc """
  The four transformations of the `/author` loop as shipped: the reading
  patterns, the vocabulary EBNF, the policy template and the code template.
  Read from `priv/authoring/*.txt` at compile time. A loop record carries one
  only when the author edited it away from these.
  """

  for name <- ~w(reading grammar policy code)a do
    path = Path.expand("../../../priv/authoring/#{name}.txt", __DIR__)
    @external_resource path
    @doc "The default #{name} text."
    @spec unquote(name)() :: String.t()
    def unquote(name)(), do: unquote(File.read!(path))
  end
end
