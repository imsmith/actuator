defmodule ActuatorWeb.TransducerController do
  @moduledoc """
  Listener. A request becomes a queued job; the reply is `202` with the job id
  and where to poll it. The job's final `code` and `result` are the response
  the transducer produced.
  """
  use ActuatorWeb, :controller

  alias Actuator.{Jobs, Journal, Transducers}
  alias Actuator.Jobs.Job
  alias Actuator.Journal.Export
  alias Actuator.Transducers.Telemetry

  @doc """
  POST /t/:name — a detection: the JSON body becomes the job's token, 202
  queued, 404 if not enabled. A body with `"type": "confirmation"` and
  `"job": id` is a containment confirmation instead (PRD D5): 200, 404, or
  409 with the job's status.
  """
  def actuate(conn, %{"name" => name, "type" => "confirmation"} = params) do
    case params["job"] do
      id when is_integer(id) or is_binary(id) -> confirm(conn, name, to_string(id))
      _ -> conn |> put_status(:bad_request) |> json(%{error: "a confirmation names its job"})
    end
  end

  def actuate(conn, %{"name" => name, "type" => "corroboration"} = params) do
    caller = conn.assigns[:caller] && conn.assigns.caller.name
    job = params["job"]

    cond do
      is_nil(caller) ->
        conn |> put_status(:not_found) |> json(%{error: "no enabled transducer named #{name}"})

      not (is_integer(job) or is_binary(job)) ->
        conn |> put_status(:bad_request) |> json(%{error: "a corroboration names its job"})

      true ->
        corroborate(conn, name, to_string(job), caller)
    end
  end

  def actuate(conn, %{"name" => name} = params) do
    case Transducers.get_enabled(name) do
      %{entry_place: place} = t ->
        body = Map.delete(params, "name")
        caller = conn.assigns[:caller] && conn.assigns.caller.name

        with :ok <- validate(t, body),
             :ok <- room(t),
             {:ok, job} <- Jobs.enqueue_detection(t, body, caller: caller) do
          Telemetry.listener(:accepted, %{transducer: name, place: place, job_id: job.id})
          href = ~p"/t/#{name}/jobs/#{job.id}"

          conn
          |> put_status(:accepted)
          |> put_resp_header("location", href)
          |> json(%{status: "queued", job: job.id, transducer: name, place: place, href: href})
        else
          {:error, violations} when is_list(violations) ->
            Journal.Rejections.record(name, "422", %{
              "caller" => caller,
              "fields" => violations |> Enum.map(& &1.field) |> Enum.take(50)
            })

            Telemetry.listener(:rejected, %{transducer: name, reason: :invalid})

            conn
            |> put_status(:unprocessable_entity)
            |> json(%{error: "invalid detection", violations: violations})

          {:duplicate, job} ->
            Journal.record!(%{
              topic: "run.duplicate",
              job_id: job.id,
              transducer: name,
              data: %{"detection_id" => job.detection_id, "caller" => caller}
            })

            Telemetry.listener(:duplicate, %{transducer: name, place: place, job_id: job.id})
            href = ~p"/t/#{name}/jobs/#{job.id}"

            conn
            |> put_status(:ok)
            |> put_resp_header("location", href)
            |> json(%{status: "duplicate", job: job.id, transducer: name, href: href})

          {:error, :queue_full} ->
            Journal.Rejections.record(name, "503", %{"caller" => caller})

            Telemetry.listener(:rejected, %{transducer: name, reason: :queue_full})

            conn
            |> put_status(:service_unavailable)
            |> put_resp_header("retry-after", "5")
            |> json(%{error: "queue full"})
        end

      nil ->
        Telemetry.listener(:rejected, %{transducer: name, reason: :not_enabled})
        conn |> put_status(:not_found) |> json(%{error: "no enabled transducer named #{name}"})
    end
  rescue
    # No run starts unrecorded (PRD PR-09): the caller retries once the journal is back.
    Journal.WriteError ->
      Telemetry.listener(:rejected, %{transducer: name, reason: :journal_unavailable})
      unavailable(conn)
  end

  defp corroborate(conn, name, job, caller) do
    case Jobs.corroborate(name, job, caller) do
      {:ok, counts} ->
        json(conn, %{
          status: "corroborated",
          job: job,
          corroborations: counts.corroborations,
          required: counts.required
        })

      {:error, :not_found} ->
        conn |> put_status(:not_found) |> json(%{error: "no job #{job} for #{name}"})

      {:error, {:status, status}} ->
        conn
        |> put_status(:conflict)
        |> json(%{error: "the run is #{status}, not pending approval"})
    end
  rescue
    Journal.WriteError ->
      Telemetry.listener(:rejected, %{transducer: name, reason: :journal_unavailable})
      unavailable(conn)
  end

  defp room(_t), do: if(Jobs.queue_full?(), do: {:error, :queue_full}, else: :ok)

  # A version with no data model (a legacy upload) skips validation.
  defp validate(t, body) do
    case Actuator.Versions.current(t) do
      nil ->
        :ok

      version ->
        case Actuator.DataModel.for_version(version) do
          nil -> :ok
          source -> Actuator.DataModel.validate(source, body)
        end
    end
  end

  defp confirm(conn, name, id) do
    case Jobs.confirm(name, id) do
      {:ok, job} ->
        json(conn, %{status: "confirmed", job: job.id, confirmed_at: job.confirmed_at})

      {:error, :not_found} ->
        conn |> put_status(:not_found) |> json(%{error: "no job #{id} for #{name}"})

      {:error, :already_confirmed} ->
        conn |> put_status(:conflict) |> json(%{error: "job #{id} is already confirmed"})

      {:error, {:status, status}} ->
        conn |> put_status(:conflict) |> json(%{error: "job #{id} is #{status}"})
    end
  rescue
    Journal.WriteError -> unavailable(conn)
  end

  # The message would carry the driver's error, SQL included; the caller needs only the fact.
  defp unavailable(conn) do
    conn
    |> put_status(:service_unavailable)
    |> put_resp_header("retry-after", "5")
    |> json(%{error: "journal unavailable"})
  end

  @doc "GET /t/:name/mttc — mean time to containment and run counts, from the journal."
  def mttc(conn, %{"name" => name}) do
    case Transducers.get_by_name(name) do
      nil -> conn |> put_status(:not_found) |> json(%{error: "no transducer named #{name}"})
      t -> json(conn, Actuator.Jobs.Mttc.report(t))
    end
  end

  @doc "GET /t/:name/jobs/:id/journal — the job's journal as a CloudEvents 1.0 batch."
  def journal(conn, %{"name" => name, "id" => id} = params) do
    case Jobs.get(name, id) do
      %Job{} = job ->
        send_journal(conn, job, params["lineage"] == "true")

      nil ->
        conn |> put_status(:not_found) |> json(%{error: "no job #{id} for #{name}"})
    end
  end

  @doc "GET /t/:name/detections/:id/journal — the run for a detection id, with the policy behind it (PRD PR-20)."
  def detection_journal(conn, %{"name" => name, "id" => id}) do
    case Jobs.by_detection(name, id) do
      %Job{} = job ->
        send_journal(conn, job, true)

      nil ->
        conn |> put_status(:not_found) |> json(%{error: "no run for detection #{id} on #{name}"})
    end
  end

  defp send_journal(conn, job, lineage?) do
    events =
      if lineage?,
        do: Export.with_lineage(job),
        else: job.id |> Journal.for_job() |> Export.to_cloudevents()

    conn
    |> put_resp_content_type("application/cloudevents-batch+json")
    |> send_resp(200, Jason.encode!(events))
  end

  @doc "GET /t/:name/jobs/:id — the job's status, code, and result."
  def job(conn, %{"name" => name, "id" => id}) do
    case Jobs.get(name, id) do
      %Job{} = job -> json(conn, Job.view(job))
      nil -> conn |> put_status(:not_found) |> json(%{error: "no job #{id} for #{name}"})
    end
  end
end
