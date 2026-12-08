defmodule Actuator.Authoring.Namespaces do
  @moduledoc """
  A YANG module's Anemos namespace: its declared `prefix` upper-cased
  (`avx` → `AVX`, so `AVX_` events and `[AVX::` commands), or derived from
  the name when there is no prefix (`openconfig-bfd` → `BFD`). The author
  sets another with `namespace NAME` at the data model prompt; a collision
  is a lint, nothing is bent.
  """

  @org ~w(ietf iana openconfig oc ieee org urn)
  @generic ~w(common types type model models base yang)

  @type lint :: %{msg: String.t(), sev: :err}

  @doc "The namespace of a module from its prefix, else from its name."
  @spec of(String.t(), String.t() | nil) :: String.t()
  def of(_name, prefix) when is_binary(prefix) and prefix != "",
    do: prefix |> String.upcase() |> String.replace(~r/[^A-Z0-9]/, "_")

  def of(name, _) do
    tokens = name |> String.downcase() |> String.split(~r/[-_.:]/, trim: true)
    t1 = Enum.reject(tokens, &(&1 in @org))
    t2 = Enum.reject(t1, &(&1 in @generic))

    [t2, t1, tokens]
    |> Enum.find(&(&1 != []))
    |> Enum.join("_")
    |> String.upcase()
  end

  @doc """
  Namespace → source name for the target spec and the imported modules,
  with the author's overrides. The target comes first; a module whose
  namespace is already taken is left out with a lint.
  """
  @spec table([%{name: String.t(), prefix: String.t() | nil}], %{name: String.t()}, %{
          String.t() => String.t()
        }) ::
          {%{String.t() => String.t()}, [lint]}
  def table(modules, %{name: target}, overrides) do
    target_ns = Map.get(overrides, target, String.upcase(target))

    Enum.reduce(modules, {%{target_ns => target}, []}, fn m, {table, lints} ->
      ns = Map.get(overrides, m.name, of(m.name, m.prefix))

      case table do
        %{^ns => other} ->
          {table,
           lints ++
             [
               %{
                 msg:
                   "namespace #{ns}: #{other} and #{m.name} — set another at the prompt: namespace NAME",
                 sev: :err
               }
             ]}

        _ ->
          {Map.put(table, ns, m.name), lints}
      end
    end)
  end
end
