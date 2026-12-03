defmodule Actuator.Journal.Export do
  @moduledoc """
  Journal entries as a CloudEvents 1.0 batch, and the verifier that recomputes
  the chain from the batch alone (PRD PR-09). `address` and `prev` travel as
  extension attributes; everything the address was computed over is in the
  event, so an auditor needs nothing but the file.
  """

  alias Actuator.Journal
  alias Actuator.Journal.Entry

  @type cloudevent :: %{String.t() => term}

  @doc "Entries, oldest first, as CloudEvents."
  @spec to_cloudevents([Entry.t()]) :: [cloudevent]
  def to_cloudevents(entries) do
    Enum.map(entries, fn %Entry{event: ev} = e ->
      %{
        "specversion" => "1.0",
        "id" => ev["id"],
        "source" => "/t/#{e.transducer || "actuator"}",
        "type" => "org.actuator." <> e.topic,
        "time" => ev["timestamp"],
        "subject" => e.job_id && "jobs/#{e.job_id}",
        "datacontenttype" => "application/json",
        "data" => ev["data"],
        "correlationid" => ev["correlation_id"],
        "eventtype" => ev["type"],
        "eventsource" => ev["source"],
        "schema" => ev["schema"],
        "version" => ev["version"],
        "address" => e.address,
        "prev" => e.prev
      }
    end)
  end

  @doc """
  A run with the policy behind it (PRD PR-20): the job's entries, then this
  node's entries for the job's version, then the entries carried over the
  channel in that version's `version.lineage` entry. The carried entries keep
  their own addresses; a verifier counts their chain as gaps.
  """
  @spec with_lineage(Actuator.Jobs.Job.t()) :: [cloudevent]
  def with_lineage(%Actuator.Jobs.Job{} = job) do
    own = Journal.for_job(job.id)

    {version_entries, carried} =
      case job.version do
        %{number: number} ->
          entries = Journal.for_version(job.transducer, number)
          {Enum.reject(entries, &(&1.topic == "version.lineage")), carried(entries)}

        _ ->
          {[], []}
      end

    # In chain order: a `version.retired` written right after the last run on
    # the version has that run's terminal entry as its `prev`.
    to_cloudevents(Enum.sort_by(own ++ version_entries, & &1.id)) ++ carried
  end

  defp carried(entries) do
    entries
    |> Enum.filter(&(&1.topic == "version.lineage"))
    |> Enum.flat_map(&(&1.event["data"]["entries"] || []))
  end

  @doc """
  Recomputes every address from the batch. The first entry's `prev` is taken
  as given, so an export that starts mid-chain verifies from its own start;
  entries of other runs between two of ours are counted as gaps. See
  `Actuator.Journal.check_chain/1`.
  """
  @spec verify([cloudevent]) :: Journal.verification()
  def verify(events) do
    events
    |> Enum.map(&{&1["prev"], &1["address"], event_map(&1)})
    |> Journal.check_chain()
  end

  # The inverse of to_cloudevents/1 for the chained fields.
  defp event_map(ce) do
    %{
      "id" => ce["id"],
      "timestamp" => ce["time"],
      "type" => ce["eventtype"],
      "topic" => String.replace_prefix(ce["type"] || "", "org.actuator.", ""),
      "source" => ce["eventsource"],
      "data" => ce["data"],
      "correlation_id" => ce["correlationid"],
      "schema" => ce["schema"],
      "version" => ce["version"]
    }
  end
end
