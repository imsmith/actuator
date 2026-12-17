defmodule Actuator.Transducers do
  @moduledoc "Transducer definitions: stored `cpn-spec` nets with an entry place."

  import Ecto.Query, warn: false
  alias Actuator.ApiSpecs.ApiSpec
  alias Actuator.Repo
  alias Actuator.Transducers.{Action, Binding, Transducer}
  alias Actuator.Versions
  alias Actuator.Versions.Version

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

  @doc "Fetches an enabled definition with a deployed version by name, or `nil`."
  @spec get_enabled(String.t()) :: Transducer.t() | nil
  def get_enabled(name) do
    Repo.one(
      from t in Transducer,
        where: t.name == ^name and t.enabled and not is_nil(t.current_version_id)
    )
  end

  @doc """
  The legacy create path (file upload, admin form): the transducer and its
  version 1, deployed at once by the principal `system`. The authoring
  session goes through `Actuator.Versions.create_draft/3` instead and
  deploys nothing.
  """
  @spec create_transducer(map) :: {:ok, Transducer.t()} | {:error, Ecto.Changeset.t()}
  def create_transducer(attrs) do
    Repo.transaction(fn ->
      with {:ok, t} <- %Transducer{} |> Transducer.changeset(attrs) |> Repo.insert(),
           {:ok, v} <- Versions.create_draft(t, content(t), "system"),
           {:ok, v} <- Versions.approve(v, "system"),
           {:ok, _} <- Versions.deploy(v) do
        Repo.get!(Transducer, t.id)
      else
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  @doc """
  Updates a definition. A change to the content deploys a new version by
  `system`, and jobs already accepted finish on theirs; a change to the
  flags alone touches no version.
  """
  @spec update_transducer(Transducer.t(), map) ::
          {:ok, Transducer.t()} | {:error, Ecto.Changeset.t()}
  def update_transducer(%Transducer{} = t, attrs) do
    {changeset, _net} = review_transducer(t, attrs, list_bindings(t))

    content_changed? =
      Enum.any?([:source, :entry_place, :time_budget_ms], &Map.has_key?(changeset.changes, &1))

    Repo.transaction(fn ->
      with {:ok, t} <- Repo.update(changeset),
           {:ok, t} <- redeploy(t, content_changed?) do
        t
      else
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  defp redeploy(t, false), do: {:ok, t}

  defp redeploy(t, true) do
    with {:ok, v} <- Versions.create_draft(t, content(t), "system"),
         :ok <- copy_bindings(Versions.current(t), v),
         {:ok, v} <- Versions.approve(v, "system"),
         {:ok, _} <- Versions.deploy(v) do
      {:ok, Repo.get!(Transducer, t.id)}
    end
  end

  # The legacy edit changes the net only; the actions carry over.
  defp copy_bindings(nil, _to), do: :ok

  defp copy_bindings(%Version{} = from, %Version{} = to) do
    from
    |> list_bindings()
    |> Enum.reduce_while(:ok, fn b, :ok ->
      attrs =
        Map.take(b, [
          :transition,
          :operation_id,
          :slots,
          :effect,
          :snapshot_operation_id,
          :timeout_ms
        ])

      case %Binding{} |> Binding.changeset(attrs, to, b.api_spec) |> Repo.insert() do
        {:ok, _} -> {:cont, :ok}
        {:error, changeset} -> {:halt, {:error, changeset}}
      end
    end)
  end

  defp content(%Transducer{} = t),
    do: %{source: t.source, entry_place: t.entry_place, time_budget_ms: t.time_budget_ms}

  @doc """
  Inspects a definition against the current version's bindings without saving
  it: the changeset and, when the source parses, the net. A source that drops a
  transition still bound to an operation is refused.
  """
  @spec review_transducer(Transducer.t(), map, [Binding.t()]) ::
          {Ecto.Changeset.t(), ExCpn.Net.t() | nil}
  def review_transducer(%Transducer{} = t, attrs, bindings) do
    {changeset, net} = Transducer.review(t, attrs)

    if net do
      changeset =
        Enum.reduce(bindings, changeset, fn binding, changeset ->
          if ExCpn.Net.transition(net, binding.transition) do
            changeset
          else
            Ecto.Changeset.add_error(
              changeset,
              :source,
              "Transition %{transition} has a binding. Restore the transition or remove its binding before saving.",
              transition: binding.transition
            )
          end
        end)

      {changeset, net}
    else
      {changeset, nil}
    end
  end

  @doc "Deletes a definition and its jobs."
  @spec delete_transducer(Transducer.t()) :: {:ok, Transducer.t()} | {:error, Ecto.Changeset.t()}
  def delete_transducer(%Transducer{} = t), do: Repo.delete(t)

  @doc """
  The `ExCpn.Instance` actions for a version's bindings, by transition
  name. `context` carries the job id so snapshots can be recorded against it.
  A transducer stands for its current version.
  """
  @spec actions(Version.t() | Transducer.t(), ExCpn.Net.t(), Action.context()) ::
          %{String.t() => ExCpn.Instance.action()}
  def actions(version_or_transducer, %ExCpn.Net{} = net, context \\ %{}) do
    Map.new(list_bindings(version_or_transducer), fn b ->
      {b.transition, Action.build(b, ExCpn.Net.transition(net, b.transition), context)}
    end)
  end

  @doc "Bindings of a version with `api_spec` loaded, in transition order. A transducer stands for its current version."
  @spec list_bindings(Version.t() | Transducer.t()) :: [Binding.t()]
  def list_bindings(%Version{id: id}) do
    Repo.all(
      from b in Binding, where: b.version_id == ^id, order_by: b.transition, preload: :api_spec
    )
  end

  def list_bindings(%Transducer{current_version_id: nil}), do: []
  def list_bindings(%Transducer{} = t), do: list_bindings(Versions.current(t))

  @doc """
  Binds a transition to an operation. Takes effect on the next job. `slots`
  maps template slot names to token fields; empty means the whole token is
  the request. `opts`: `:effect` (default `"observe"`), `:snapshot` (the
  operation whose response is the before-state; required for `tighten` and
  `relax`), `:timeout_ms` (default 10_000).
  """
  @spec bind(
          Version.t() | Transducer.t(),
          String.t(),
          ApiSpec.t(),
          String.t(),
          %{String.t() => String.t()},
          keyword
        ) ::
          {:ok, Binding.t()} | {:error, Ecto.Changeset.t()}
  def bind(version_or_transducer, transition, spec, operation_id, slots \\ %{}, opts \\ [])

  def bind(%Transducer{} = t, transition, spec, operation_id, slots, opts),
    do: bind(Versions.current(t), transition, spec, operation_id, slots, opts)

  def bind(
        %Version{} = v,
        transition,
        %ApiSpec{} = spec,
        operation_id,
        slots,
        opts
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

    with {:ok, binding} <- %Binding{} |> Binding.changeset(attrs, v, spec) |> Repo.insert() do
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
