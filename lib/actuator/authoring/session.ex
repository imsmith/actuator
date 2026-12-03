defmodule Actuator.Authoring.Session do
  @moduledoc """
  One evaluation of a policy document against a catalog (PRD PR-01): the
  whole projection, re-derived on every edit. Pure, no process, no
  database, no network. `accept/3` is the one function that writes.
  """

  alias Actuator.Authoring.{Catalog, Derive, Document, Simulate}

  defmodule Projection do
    @moduledoc "Everything the authoring page shows for one document."
    defstruct document: nil,
              statement: "",
              terms: %{},
              yang_source: "",
              net: nil,
              net_source: "",
              templates: [],
              sample: %{},
              simulation: nil,
              diagnostics: [],
              elapsed_ms: 0

    @type t :: %__MODULE__{
            document: Document.t(),
            statement: String.t(),
            terms: %{String.t() => String.t()},
            yang_source: String.t(),
            net: ExCpn.Net.t() | nil,
            net_source: String.t(),
            templates: [Derive.resolved()],
            sample: map(),
            simulation: Simulate.result() | nil,
            diagnostics: [String.t()],
            elapsed_ms: non_neg_integer
          }
  end

  @doc "Evaluates the document. Never raises; a net that does not parse leaves `net` and `simulation` nil."
  @spec evaluate(String.t(), Catalog.t()) :: Projection.t()
  def evaluate(markdown, %Catalog{} = catalog) do
    {micros, projection} = :timer.tc(fn -> project(markdown, catalog) end)
    %{projection | elapsed_ms: div(micros, 1000)}
  end

  defp project(markdown, catalog) do
    doc = Document.parse(markdown)
    resolved = Derive.resolve_actions(doc, catalog)
    terms = Derive.terms(doc, catalog)
    net_source = Derive.net(doc, resolved)
    sample = Derive.sample(doc, terms)

    {net, simulation} =
      case ExCpn.parse(net_source) do
        {:ok, net} -> {net, Simulate.run(net, resolved, sample)}
        {:error, _} -> {nil, nil}
      end

    %Projection{
      document: doc,
      statement: Derive.statement(doc, resolved),
      terms: terms,
      yang_source: Derive.yang(doc, terms),
      net: net,
      net_source: net_source,
      templates: resolved,
      sample: sample,
      simulation: simulation,
      diagnostics:
        Enum.map(doc.problems, fn {l, m} -> "line #{l}: #{m}" end) ++
          Derive.diagnostics(doc, catalog, resolved)
    }
  end
end
