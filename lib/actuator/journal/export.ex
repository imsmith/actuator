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
  Recomputes every address from the batch. The first entry's `prev` is taken
  as given, so an export that starts mid-chain verifies from its own start.
  """
  @spec verify([cloudevent]) :: :ok | {:error, {:altered, non_neg_integer, String.t()}}
  def verify(events) do
    events
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, nil}, fn {ce, i}, {:ok, expected_prev} ->
      prev_ok? = is_nil(expected_prev) or ce["prev"] == expected_prev

      if prev_ok? and Journal.address(ce["prev"], event_map(ce)) == ce["address"],
        do: {:cont, {:ok, ce["address"]}},
        else: {:halt, {:error, {:altered, i, ce["address"]}}}
    end)
    |> case do
      {:ok, _} -> :ok
      error -> error
    end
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
