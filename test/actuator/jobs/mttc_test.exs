defmodule Actuator.Jobs.MttcTest do
  use Actuator.DataCase, async: false

  import Actuator.TransducersFixtures
  alias Actuator.{Jobs, Journal, Repo}
  alias Actuator.Jobs.{Job, Mttc}

  # A succeeded job whose acceptance and confirmation are `seconds` apart in the journal.
  defp contained(t, seconds, confirm? \\ true) do
    job = Jobs.enqueue(t, %{"x" => 1})
    t0 = ~U[2026-01-01 00:00:00.000000Z]
    [accepted | _] = Journal.for_job(job.id)

    Repo.query!("UPDATE journal SET recorded_at = ? WHERE id = ?", [
      DateTime.to_iso8601(t0),
      accepted.id
    ])

    job = job |> Ecto.Changeset.change(status: "succeeded", code: 200) |> Repo.update!()

    if confirm? do
      {:ok, job} = Jobs.confirm(t.name, job.id, at: DateTime.add(t0, seconds, :second))
      job
    else
      job
    end
  end

  test "mean, p50 and p95 over confirmed runs; unconfirmed excluded and counted" do
    t = transducer_fixture()
    for s <- [40, 60, 80], do: contained(t, s)
    contained(t, 999, false)
    Jobs.enqueue(t, %{"x" => 2})

    report = Mttc.report(t)
    assert report.mttc_s == 60.0
    assert report.p50_s == 60.0
    assert report.p95_s == 80.0
    assert report.confirmed == 3
    assert report.unconfirmed_succeeded == 1
    assert report.counts["succeeded"] == 4 and report.counts["queued"] == 1
    assert report.reason == nil
  end

  test "no confirmed runs gives no time and a reason" do
    t = transducer_fixture()
    contained(t, 10, false)

    assert %{mttc_s: nil, p50_s: nil, p95_s: nil, confirmed: 0, reason: "no confirmed runs"} =
             Mttc.report(t)
  end

  test "only a succeeded job can be confirmed, and only once" do
    t = transducer_fixture()
    job = Jobs.enqueue(t, %{"x" => 1})
    assert {:error, {:status, "queued"}} = Jobs.confirm(t.name, job.id)
    job |> Ecto.Changeset.change(status: "failed", code: 500) |> Repo.update!()
    assert {:error, {:status, "failed"}} = Jobs.confirm(t.name, job.id)
    job |> Ecto.Changeset.change(status: "succeeded", code: 200) |> Repo.update!()
    assert {:ok, %Job{confirmed_at: %DateTime{} = first}} = Jobs.confirm(t.name, job.id)
    assert {:error, :already_confirmed} = Jobs.confirm(t.name, job.id)
    assert Jobs.get(t.name, job.id).confirmed_at == first
    assert {:error, :not_found} = Jobs.confirm(t.name, 99_999)
    assert Enum.count(Journal.for_job(job.id), &(&1.topic == "run.confirmed")) == 1
  end

  test "two concurrent confirmations: one stands, one is refused, one entry" do
    t = transducer_fixture()
    job = contained(t, 1, false)

    results =
      1..2
      |> Task.async_stream(fn _ -> Jobs.confirm(t.name, job.id) end, timeout: :infinity)
      |> Enum.map(fn {:ok, r} -> r end)

    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    assert Enum.count(results, &(&1 == {:error, :already_confirmed})) == 1
    assert Enum.count(Journal.for_job(job.id), &(&1.topic == "run.confirmed")) == 1
  end
end
