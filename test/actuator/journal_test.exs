defmodule Actuator.JournalTest do
  use Actuator.DataCase, async: false

  import Actuator.TransducersFixtures
  alias Actuator.{Jobs, Journal, Repo}

  defp job do
    t = transducer_fixture()
    Jobs.enqueue(t, %{"x" => 1})
  end

  test "entries form one chain and verify" do
    j = job()

    a =
      Journal.record!(%{
        topic: "test.one",
        job_id: j.id,
        transducer: j.transducer,
        data: %{"n" => 1}
      })

    b = Journal.record!(%{topic: "test.two", job_id: j.id, transducer: j.transducer})
    c = Journal.record!(%{topic: "test.three"})
    assert b.prev == a.address and c.prev == b.address
    assert Journal.head() == c.address
    assert {:ok, %{gaps: 0}} = Journal.verify_all()

    assert Enum.map(Journal.for_job(j.id), & &1.topic) -- ["run.accepted", "run.token"] == [
             "test.one",
             "test.two"
           ]
  end

  test "an altered row is reported at its index" do
    _ = job()
    Journal.record!(%{topic: "a"})
    b = Journal.record!(%{topic: "b"})
    Journal.record!(%{topic: "c"})

    Repo.query!("UPDATE journal SET event = json_set(event, '$.data.tampered', 1) WHERE id = ?", [
      b.id
    ])

    all = Repo.all(from e in Journal.Entry, order_by: e.id)
    idx = Enum.find_index(all, &(&1.id == b.id))
    assert {:error, {:altered, ^idx, _}} = Journal.verify_all()
  end

  test "status as of an instant" do
    j = job()
    t0 = DateTime.add(DateTime.utc_now(), -100, :second)
    Journal.record!(%{topic: "run.accepted", job_id: j.id, at: t0})

    Journal.record!(%{
      topic: "run.terminal",
      job_id: j.id,
      data: %{"status" => "succeeded"},
      at: DateTime.add(t0, 50, :second)
    })

    assert Journal.status_as_of(j.id, DateTime.add(t0, 10, :second)) == "running"
    assert Journal.status_as_of(j.id, DateTime.add(t0, 60, :second)) == "succeeded"
    assert Journal.status_as_of(j.id, DateTime.add(t0, -10, :second)) == "unknown"
  end

  test "at: sets the recorded timestamp" do
    at = ~U[2026-01-01 00:00:00.000000Z]
    e = Journal.record!(%{topic: "t", at: at})
    assert e.recorded_at == at
    assert e.event["timestamp"] == DateTime.to_iso8601(at)
  end

  test "two concurrent writers never fork the chain" do
    1..2
    |> Task.async_stream(fn n -> for i <- 1..10, do: Journal.record!(%{topic: "w#{n}.#{i}"}) end,
      max_concurrency: 2,
      timeout: :infinity
    )
    |> Stream.run()

    entries = Repo.all(from e in Journal.Entry, order_by: e.id)
    assert length(entries) >= 20
    prevs = Enum.map(entries, & &1.prev)
    assert length(Enum.uniq(prevs)) == length(prevs)
    assert {:ok, %{gaps: 0}} = Journal.verify_all()
  end

  test "a deleted row is a gap, and the whole table may have none" do
    for i <- 1..4, do: Journal.record!(%{topic: "t.#{i}"})
    [_, _, third | _] = Repo.all(from e in Journal.Entry, order_by: e.id)
    Repo.query!("DELETE FROM journal WHERE id = ?", [third.id])
    assert {:error, {:gap, 2}} = Journal.verify_all()
  end
end
