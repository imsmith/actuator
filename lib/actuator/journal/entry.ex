defmodule Actuator.Journal.Entry do
  @moduledoc """
  One immutable journal row: a `Comn.Events.EventStruct` as a map, the
  address of the entry before it, and its own content address. Rows are
  inserted and never updated or deleted.
  """
  use Ecto.Schema

  @type t :: %__MODULE__{}

  schema "journal" do
    field :transducer, :string
    field :topic, :string
    field :event, :map
    field :prev, :string
    field :address, :string
    field :recorded_at, :utc_datetime_usec
    belongs_to :job, Actuator.Jobs.Job
  end
end
