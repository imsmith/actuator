defmodule Actuator.Transducers do
  @moduledoc "Transducer definitions: stored `cpn-spec` nets with an entry place."

  import Ecto.Query, warn: false
  alias Actuator.ApiSpecs.ApiSpec
  alias Actuator.Repo
  alias Actuator.Transducers.{Action, Binding, Transducer}

  @doc "All definitions by name."
  @spec list_transducers() :: [Transducer.t()]
  def list_transducers, do: Repo.all(from t in Transducer, order_by: t.name)

  @doc "Definitions that should be running."
  @spec list_enabled() :: [Transducer.t()]
  def list_enabled, do: Repo.all(from t in Transducer, where: t.enabled, order_by: t.name)

  @doc "Fetches by id; raises when missing."
  @spec get_transducer!(integer | String.t()) :: Transducer.t()
  def get_transducer!(id), do: Repo.get!(Transducer, id)

  @doc "Fetches by name, or `nil`."
  @spec get_by_name(String.t()) :: Transducer.t() | nil
  def get_by_name(name), do: Repo.get_by(Transducer, name: name)

  @doc "Fetches an enabled definition by name, or `nil`."
  @spec get_enabled(String.t()) :: Transducer.t() | nil
  def get_enabled(name), do: Repo.get_by(Transducer, name: name, enabled: true)

  @doc "Creates a definition. The next job for its name runs the new source."
  @spec create_transducer(map) :: {:ok, Transducer.t()} | {:error, Ecto.Changeset.t()}
  def create_transducer(attrs) do
    %Transducer{} |> Transducer.changeset(attrs) |> Repo.insert()
  end

  @doc "Updates a definition. Jobs already running finish on the old source."
  @spec update_transducer(Transducer.t(), map) ::
          {:ok, Transducer.t()} | {:error, Ecto.Changeset.t()}
  def update_transducer(%Transducer{} = t, attrs) do
    t |> Transducer.changeset(attrs) |> Repo.update()
  end

  @doc "Deletes a definition and its jobs."
  @spec delete_transducer(Transducer.t()) :: {:ok, Transducer.t()} | {:error, Ecto.Changeset.t()}
  def delete_transducer(%Transducer{} = t), do: Repo.delete(t)

  @doc """
  The `ExCpn.Instance` actions for a definition's bindings, by transition
  name. `context` carries the job id so snapshots can be recorded against it.
  """
  @spec actions(Transducer.t(), ExCpn.Net.t(), Action.context()) ::
          %{String.t() => ExCpn.Instance.action()}
  def actions(%Transducer{} = t, %ExCpn.Net{} = net, context \\ %{}) do
    Map.new(list_bindings(t), fn b ->
      {b.transition, Action.build(b, ExCpn.Net.transition(net, b.transition), context)}
    end)
  end

  @doc "Bindings for a transducer with `api_spec` loaded, in transition order."
  @spec list_bindings(Transducer.t()) :: [Binding.t()]
  def list_bindings(%Transducer{id: id}) do
    Repo.all(
      from b in Binding, where: b.transducer_id == ^id, order_by: b.transition, preload: :api_spec
    )
  end

  @doc """
  Binds a transition to an operation. Takes effect on the next job. `slots`
  maps template slot names to token fields; empty means the whole token is
  the request. `opts`: `:effect` (default `"observe"`), `:snapshot` (the
  operation whose response is the before-state; required for `tighten` and
  `relax`), `:timeout_ms` (default 10_000).
  """
  @spec bind(
          Transducer.t(),
          String.t(),
          ApiSpec.t(),
          String.t(),
          %{String.t() => String.t()},
          keyword
        ) ::
          {:ok, Binding.t()} | {:error, Ecto.Changeset.t()}
  def bind(
        %Transducer{} = t,
        transition,
        %ApiSpec{} = spec,
        operation_id,
        slots \\ %{},
        opts \\ []
      ) do
    attrs =
      %{
        transition: transition,
        operation_id: operation_id,
        slots: if(slots == %{}, do: nil, else: Binding.encode_slots(slots))
      }
      |> maybe_put(:effect, opts[:effect])
      |> maybe_put(:snapshot_operation_id, opts[:snapshot])
      |> maybe_put(:timeout_ms, opts[:timeout_ms])

    with {:ok, binding} <- %Binding{} |> Binding.changeset(attrs, t, spec) |> Repo.insert() do
      {:ok, %{binding | api_spec: spec}}
    end
  end

  @doc "Removes a binding. Takes effect on the next job."
  @spec unbind(Binding.t()) :: {:ok, Binding.t()} | {:error, Ecto.Changeset.t()}
  def unbind(%Binding{} = binding), do: Repo.delete(binding)

  @doc "Changeset for forms."
  @spec change_transducer(Transducer.t(), map) :: Ecto.Changeset.t()
  def change_transducer(%Transducer{} = t, attrs \\ %{}), do: Transducer.changeset(t, attrs)
  defp maybe_put(attrs, _key, nil), do: attrs
  defp maybe_put(attrs, key, value), do: Map.put(attrs, key, value)
end
