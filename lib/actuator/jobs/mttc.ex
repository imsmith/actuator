defmodule Actuator.Jobs.Mttc do
  @moduledoc """
  Mean time to containment (PRD PR-10): from a run's acceptance to the
  caller's containment confirmation, both read from the journal, averaged
  over contained runs that were confirmed. Also run counts by status, and
  the p50 and p95 of time to containment.
  """

  import Ecto.Query, only: [from: 2]

  alias Actuator.Jobs.Job
  alias Actuator.Journal.Entry
  alias Actuator.Repo
  alias Actuator.Transducers.Transducer

  @type report :: %{
          mttc_s: float | nil,
          p50_s: float | nil,
          p95_s: float | nil,
          confirmed: non_neg_integer,
          unconfirmed_contained: non_neg_integer,
          counts: %{String.t() => non_neg_integer},
          reason: String.t() | nil
        }

  @doc "The report for one transducer."
  @spec report(Transducer.t()) :: report
  def report(%Transducer{id: id}) do
    counts =
      Repo.all(
        from j in Job,
          where: j.transducer_id == ^id,
          group_by: j.status,
          select: {j.status, count(j.id)}
      )
      |> Map.new()
      |> then(
        &Map.merge(
          %{"queued" => 0, "running" => 0, "contained" => 0, "failed" => 0, "reversed" => 0},
          &1
        )
      )

    confirmed_ids =
      Repo.all(
        from j in Job,
          where:
            j.transducer_id == ^id and j.status == "contained" and not is_nil(j.confirmed_at),
          select: j.id
      )

    times =
      confirmed_ids
      |> Enum.map(&time_to_containment/1)
      |> Enum.reject(&is_nil/1)
      |> Enum.sort()

    unconfirmed =
      Repo.one(
        from j in Job,
          where: j.transducer_id == ^id and j.status == "contained" and is_nil(j.confirmed_at),
          select: count(j.id)
      )

    case times do
      [] ->
        %{
          mttc_s: nil,
          p50_s: nil,
          p95_s: nil,
          confirmed: 0,
          unconfirmed_contained: unconfirmed,
          counts: counts,
          reason: "no confirmed runs"
        }

      _ ->
        %{
          mttc_s: Float.round(Enum.sum(times) / length(times), 3),
          p50_s: percentile(times, 50),
          p95_s: percentile(times, 95),
          confirmed: length(times),
          unconfirmed_contained: unconfirmed,
          counts: counts,
          reason: nil
        }
    end
  end

  # Seconds from run.accepted to run.confirmed, from the journal's own timestamps.
  defp time_to_containment(job_id) do
    stamps =
      Repo.all(
        from e in Entry,
          where: e.job_id == ^job_id and e.topic in ["run.accepted", "run.confirmed"],
          select: {e.topic, e.recorded_at}
      )
      |> Map.new()

    with %DateTime{} = a <- stamps["run.accepted"], %DateTime{} = c <- stamps["run.confirmed"] do
      DateTime.diff(c, a, :microsecond) / 1_000_000
    else
      _ -> nil
    end
  end

  # ponytail: nearest-rank percentile over the sorted list
  defp percentile(sorted, p) do
    n = length(sorted)
    rank = max(1, Float.ceil(p / 100 * n) |> trunc())
    Float.round(Enum.at(sorted, rank - 1) * 1.0, 3)
  end
end
