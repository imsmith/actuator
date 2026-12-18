defmodule ActuatorWeb.ChannelController do
  @moduledoc """
  The deployment API an authoring environment speaks to over the channel
  (PRD PR-19): deploy an approved version's bundle, pull the journal, list
  versions. Every route sits behind `ActuatorWeb.Plugs.ChannelAuth`.
  """
  use ActuatorWeb, :controller

  import Ecto.Query, only: [from: 2]

  alias Actuator.{Artifacts, Journal, Principals, Repo, Secrets, Versions}
  alias Actuator.Journal.Export
  alias Actuator.Transducers.Transducer
  alias Actuator.Versions.Version

  @max_limit 5000

  @doc """
  POST /channel/deploy `{"bundle": {path: contents}, "approved_by": name}`.
  201 with the version and the secret names this instance does not hold;
  409 when the approver is not a principal with `approve` here; 422 when
  the bundle does not rebuild. All or nothing.
  """
  def deploy(conn, %{"bundle" => %{} = bundle, "approved_by" => by}) when is_binary(by) do
    if Principals.can?(by, "approve") do
      case Journal.serialized(fn -> import_and_deploy(bundle, by) end) do
        {:ok, %{version: v, previous: previous, diagnostics: diagnostics, secrets: secrets}} ->
          conn
          |> put_status(:created)
          |> json(%{
            transducer: transducer_name(v),
            version: v.number,
            label: v.label,
            previous: previous,
            unresolved_secrets: Enum.reject(secrets, &Secrets.exists?/1),
            diagnostics: diagnostics
          })

        {:error, :already_deployed} ->
          v = bundle["manifest.tcl"] |> label_of() |> Versions.by_label()

          json(conn, %{
            transducer: transducer_name(v),
            version: v.number,
            label: v.label,
            status: v.status
          })

        {:error, {:bindings, messages}} ->
          conn
          |> put_status(:unprocessable_entity)
          |> json(%{error: "bundle refused", bindings: messages})

        {:error, message} when is_binary(message) ->
          conn |> put_status(:unprocessable_entity) |> json(%{error: message})
      end
    else
      conn |> put_status(:conflict) |> json(%{error: "#{by} cannot approve on this instance"})
    end
  rescue
    Journal.WriteError ->
      conn
      |> put_status(:service_unavailable)
      |> put_resp_header("retry-after", "5")
      |> json(%{error: "journal unavailable"})
  end

  def deploy(conn, _params),
    do:
      conn
      |> put_status(:unprocessable_entity)
      |> json(%{error: "a deploy carries a bundle and approved_by"})

  def stream_events(conn, %{"runs" => "true"}), do: stream(conn, :runs)

  def stream_events(conn, %{"transducer" => name}) when is_binary(name) and name != "",
    do: stream(conn, name)

  def stream_events(conn, _), do: conn |> put_status(400) |> json(%{error: "transducer required"})

  defp stream(conn, scope) do
    {:ok, _} = Actuator.Events.watch(scope)

    try do
      conn =
        conn
        |> put_resp_header("cache-control", "no-store")
        |> put_resp_header("x-accel-buffering", "no")
        |> put_resp_content_type("application/x-ndjson")
        |> send_chunked(200)

      initial = if scope == :runs, do: "ready", else: %{history: Actuator.Events.recent(scope)}
      write_event(conn, scope, [Jason.encode!(initial), "\n"])
    after
      Actuator.Events.unwatch(scope)
    end
  end

  defp write_event(conn, scope, line) do
    case chunk(conn, line) do
      {:ok, conn} ->
        receive do
          {:event, {:actuator, ^scope}, event} ->
            write_event(conn, scope, [Jason.encode!(Actuator.Events.envelope(event)), "\n"])
        after
          15_000 -> write_event(conn, scope, "\n")
        end

      {:error, _} ->
        conn
    end
  end

  def events(conn, %{"transducer" => name}) when is_binary(name) and name != "" do
    conn |> put_resp_header("cache-control", "no-store") |> json(Actuator.Events.recent(name))
  end

  def events(conn, _), do: conn |> put_status(400) |> json(%{error: "transducer required"})

  @doc "GET /channel/journal?after=ID&limit=N — entries with id > after as a CloudEvents batch; `x-actuator-cursor` is the last id."
  def journal(conn, params) do
    after_id = int(params["after"], 0)
    limit = params["limit"] |> int(500) |> min(@max_limit) |> max(1)
    entries = Journal.after_id(after_id, limit)
    cursor = entries |> List.last() |> then(&((&1 && &1.id) || after_id))

    conn
    |> put_resp_header("x-actuator-cursor", Integer.to_string(cursor))
    |> put_resp_content_type("application/cloudevents-batch+json")
    |> send_resp(200, Jason.encode!(Export.to_cloudevents(entries)))
  end

  @doc "GET /channel/versions — every version on this instance, newest first."
  def versions(conn, _params) do
    rows =
      Repo.all(
        from v in Version,
          join: t in Transducer,
          on: t.id == v.transducer_id,
          order_by: [desc: v.id],
          select: %{
            transducer: t.name,
            number: v.number,
            status: v.status,
            label: v.label,
            author: v.author,
            approved_by: v.approved_by,
            deployed_at: v.deployed_at
          }
      )

    json(conn, rows)
  end

  defp import_and_deploy(bundle, by) do
    Repo.transaction(fn ->
      with {:ok, loaded} <- Artifacts.load(bundle),
           {:ok, lineage} <- verify_lineage(loaded[:lineage], loaded),
           previous = previous_number(loaded.transducer),
           {:ok, v} <- Versions.import(loaded, approved_by: by),
           {:ok, v} <- Versions.deploy(v),
           :ok <- record_lineage(v, lineage) do
        %{
          version: v,
          previous: previous,
          diagnostics: loaded.diagnostics,
          secrets:
            loaded.specs |> Enum.map(& &1.secret_name) |> Enum.reject(&is_nil/1) |> Enum.uniq()
        }
      else
        {:error, %Ecto.Changeset{} = changeset} ->
          Repo.rollback({:bindings, [binding_error(changeset)]})

        {:error, {:status, "deployed"}} ->
          Repo.rollback(:already_deployed)

        {:error, {:status, status}} ->
          Repo.rollback("version is #{status}")

        {:error, reason} when is_binary(reason) ->
          Repo.rollback(reason)

        {:error, reason} ->
          Repo.rollback(inspect(reason))
      end
    end)
  end

  # Lineage (PRD PR-20): the authoring environment's entries for the version,
  # verified as a chain before anything of the bundle takes effect.
  # A bundle made without a session (a legacy version) carries no lineage.
  defp verify_lineage(nil, _loaded), do: {:ok, nil}

  defp verify_lineage(json, loaded) when is_binary(json) do
    with {:ok, events} when is_list(events) <- Jason.decode(json),
         {:ok, _} <- Export.verify(events),
         true <- events == [] or describes?(events, loaded) do
      {:ok, {events, Artifacts.sha256(json)}}
    else
      {:error, {:altered, i, _}} -> {:error, "lineage altered at entry #{i}"}
      false -> {:error, "lineage does not describe this version"}
      _ -> {:error, "lineage.json is not a CloudEvents batch"}
    end
  end

  # Every carried entry names this transducer and version number; the
  # acceptance that started the version is among them and carries its label.
  defp describes?(events, loaded) do
    Enum.any?(events, fn e ->
      e["type"] == "org.actuator.version.accepted" and is_map(e["data"]) and
        e["data"]["label"] == loaded.label
    end) and
      Enum.all?(events, fn e ->
        is_map(e["data"]) and e["data"]["transducer"] == loaded.transducer and
          e["data"]["number"] == loaded.number
      end)
  end

  defp record_lineage(_v, nil), do: :ok
  defp record_lineage(_v, {[], _}), do: :ok

  defp record_lineage(v, {events, sha}) do
    Journal.record!(%{
      topic: "version.lineage",
      transducer: transducer_name(v),
      data: %{
        "transducer" => transducer_name(v),
        "number" => v.number,
        "label" => v.label,
        "sha256" => sha,
        "entries" => events
      }
    })

    :ok
  end

  defp previous_number(name) do
    case Repo.get_by(Transducer, name: name) do
      nil -> nil
      t -> t |> Versions.current() |> then(&(&1 && &1.number))
    end
  end

  defp binding_error(%Ecto.Changeset{changes: changes, errors: errors}) do
    subject = changes[:transition] || changes[:name] || "bundle"

    detail =
      Enum.map_join(errors, "; ", fn {field, {msg, _}} -> "#{field} #{msg}" end)

    "#{subject}: #{detail}"
  end

  defp label_of(manifest) when is_binary(manifest) do
    case Regex.run(~r/^label (\S+)$/m, manifest) do
      [_, label] -> label
      _ -> ""
    end
  end

  defp label_of(_), do: ""

  defp transducer_name(%Version{transducer_id: id}),
    do: Repo.one(from t in Transducer, where: t.id == ^id, select: t.name)

  defp int(nil, default), do: default
  defp int(value, _default) when is_integer(value), do: value

  defp int(value, default) when is_binary(value) do
    case Integer.parse(value) do
      {n, ""} -> n
      _ -> default
    end
  end
end
