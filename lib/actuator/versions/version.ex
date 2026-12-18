defmodule Actuator.Versions.Version do
  @moduledoc """
  One version of a transducer (PRD PR-14, PR-19): the net, the entry place,
  the time budget and, through its bindings, the actions. `status` runs
  `draft` → `approved` → `deployed` → `retiring` → `retired`. `label` is the
  policy label `p-<uuid>` the version carries for scope (PR-06). A job runs
  on the version it was accepted on, whatever is deployed later.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Actuator.Transducers.Transducer

  @type t :: %__MODULE__{}

  @statuses ~w(draft approved deployed retiring retired)

  schema "transducer_versions" do
    belongs_to :transducer, Transducer
    field :number, :integer
    field :status, :string, default: "draft"
    field :source, :string
    field :workbench_source, :string
    field :entry_place, :string
    field :time_budget_ms, :integer, default: 60_000
    field :label, :string
    field :author, :string
    field :approved_by, :string
    field :approved_at, :utc_datetime_usec
    field :deployed_at, :utc_datetime_usec
    field :retired_at, :utc_datetime_usec
    field :manifest, :string
    field :dry_run, :string
    field :scenarios, :string
    field :scenario_results, :string
    field :net_svg, :string
    field :context_svg, :string
    field :detection_id_field, :string
    field :statement, :string
    field :author_record, :string
    field :policies, :string
    field :rule, :string
    field :corroboration_n, :integer, default: 2

    timestamps(type: :utc_datetime)
  end

  @doc "The lifecycle, in order."
  @spec statuses() :: [String.t()]
  def statuses, do: @statuses

  @doc "Validates the content the same way a transducer's own columns are validated."
  @spec changeset(t, map) :: Ecto.Changeset.t()
  def changeset(version, attrs) do
    version
    |> cast(attrs, [
      :source,
      :workbench_source,
      :entry_place,
      :time_budget_ms,
      :label,
      :manifest,
      :dry_run,
      :scenarios,
      :author_record,
      :policies,
      :rule,
      :scenario_results,
      :net_svg,
      :context_svg,
      :detection_id_field,
      :statement,
      :corroboration_n
    ])
    |> validate_number(:corroboration_n, greater_than_or_equal_to: 2)
    |> Transducer.default_entry_place()
    |> validate_required([:source, :entry_place, :time_budget_ms, :number, :author, :label])
    |> validate_number(:time_budget_ms, greater_than: 0)
    |> Transducer.validate_net()
    |> unique_constraint([:transducer_id, :number])
  end
end
