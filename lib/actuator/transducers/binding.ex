defmodule Actuator.Transducers.Binding do
  @moduledoc """
  Binds one transition of a transducer to one operation of an API spec. When the
  transition fires, `Actuator.Transducers.Action` performs the operation with the
  consumed token and the response becomes the produced token.

  `effect` is `tighten`, `relax` or `observe`. A `tighten` or `relax` binding
  names a `snapshot_operation_id`, the operation that reads the configuration
  it is about to change; its response is the before-state that reversal
  writes back. `timeout_ms` bounds every call the binding makes.
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Actuator.ApiSpecs.ApiSpec
  alias Actuator.Transducers.Transducer

  @type t :: %__MODULE__{}

  @effects ~w(tighten relax observe)

  schema "bindings" do
    field :transition, :string
    field :operation_id, :string
    field :slots, :string
    field :effect, :string, default: "observe"
    field :snapshot_operation_id, :string
    field :timeout_ms, :integer, default: 10_000
    belongs_to :transducer, Transducer
    belongs_to :version, Actuator.Versions.Version
    belongs_to :api_spec, ApiSpec

    timestamps(type: :utc_datetime)
  end

  @doc """
  The slot bindings as a map, slot name to trigger field. Empty when the
  binding has none, in which case the whole token is the request.

      iex> Actuator.Transducers.Binding.slots_map(%Actuator.Transducers.Binding{slots: "id device state state"})
      %{"id" => "device", "state" => "state"}
      iex> Actuator.Transducers.Binding.slots_map(%Actuator.Transducers.Binding{slots: nil})
      %{}
  """
  @spec slots_map(t) :: %{String.t() => String.t()}
  def slots_map(%__MODULE__{slots: nil}), do: %{}
  def slots_map(%__MODULE__{slots: ""}), do: %{}

  def slots_map(%__MODULE__{slots: text}) do
    case ExCpn.Tcl.words(text) do
      {:ok, words} ->
        words |> Enum.chunk_every(2, 2, :discard) |> Map.new(fn [s, f] -> {s, f} end)

      _ ->
        %{}
    end
  end

  @doc """
  Serializes a slots map as the Tcl word list `slots_map/1` reads. A literal
  binding (`"on"`) is braced so the word reader keeps its quotes.

      iex> Actuator.Transducers.Binding.encode_slots(%{"id" => "light", "state" => ~s("on")})
      ~s(id light state {"on"})
  """
  @spec encode_slots(%{String.t() => String.t()}) :: String.t()
  def encode_slots(map),
    do: map |> Enum.sort() |> Enum.map_join(" ", fn {s, f} -> "#{s} #{word(f)}" end)

  defp word(f), do: if(f =~ ~r/^[\w.:-]+$/, do: f, else: "{#{f}}")

  @doc "Validates that `transition` is in the version's net and `operation_id` is in the spec."
  @spec changeset(t, map, Actuator.Versions.Version.t(), ApiSpec.t()) :: Ecto.Changeset.t()
  def changeset(binding, attrs, %Actuator.Versions.Version{} = version, %ApiSpec{} = spec) do
    binding
    |> cast(attrs, [
      :transition,
      :operation_id,
      :slots,
      :effect,
      :snapshot_operation_id,
      :timeout_ms
    ])
    |> validate_required([:transition, :operation_id, :effect, :timeout_ms])
    |> validate_inclusion(:effect, @effects, message: "is not tighten, relax or observe")
    |> validate_number(:timeout_ms, greater_than: 0)
    |> validate_snapshot(spec)
    |> validate_change(:slots, fn :slots, text ->
      case ExCpn.Tcl.words(text) do
        {:ok, words} when rem(length(words), 2) == 0 -> []
        _ -> [slots: "must be a Tcl list of slot field pairs"]
      end
    end)
    |> put_change(:transducer_id, version.transducer_id)
    |> put_change(:version_id, version.id)
    |> put_change(:api_spec_id, spec.id)
    |> validate_change(:transition, fn :transition, name ->
      if ExCpn.Net.transition(Actuator.Versions.net(version), name),
        do: [],
        else: [transition: "is not in the net"]
    end)
    |> validate_change(:operation_id, fn :operation_id, id ->
      if ApiSpec.operation(spec, id), do: [], else: [operation_id: "is not in the spec"]
    end)
    |> unique_constraint([:version_id, :transition], message: "is already bound")
  end

  # A change needs the read that precedes it (PRD PR-04); an observe does not.
  defp validate_snapshot(changeset, %ApiSpec{} = spec) do
    effect = get_field(changeset, :effect)

    case get_field(changeset, :snapshot_operation_id) do
      nil when effect in ["tighten", "relax"] ->
        add_error(changeset, :snapshot_operation_id, "is required for tighten and relax")

      nil ->
        changeset

      id ->
        case ApiSpec.operation(spec, id) do
          nil -> add_error(changeset, :snapshot_operation_id, "is not in the spec")
          %{method: "get"} -> changeset
          _ -> add_error(changeset, :snapshot_operation_id, "is not a read")
        end
    end
  end
end
