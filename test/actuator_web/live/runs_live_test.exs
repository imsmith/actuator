defmodule ActuatorWeb.RunsLiveTest do
  use ActuatorWeb.ConnCase, async: false
  import Phoenix.LiveViewTest

  import Actuator.ApiSpecsFixtures
  import Actuator.TransducersFixtures

  alias Actuator.{Jobs, Journal, Principals, Repo, Transducers, Versions}
  alias Actuator.Jobs.{Corroboration, Job}
  alias Actuator.Transducers.Action

  setup do
    Req.Test.set_req_test_to_shared(%{})
    on_exit(fn -> Req.Test.set_req_test_to_private(%{}) end)
    spec = api_spec_fixture(%{source: lamp_json(), base_url: "http://lamp.test"})
    t = transducer_fixture()

    {:ok, _} =
      Transducers.bind(t, "handle", spec, "setState", %{"id" => "device", "state" => "state"},
        effect: "tighten",
        snapshot: "getDevice"
      )

    version = Versions.current(Transducers.get_by_name(t.name))

    Req.Test.stub(Action, fn conn ->
      case conn.method do
        "GET" -> Req.Test.json(conn, labelled(%{"id" => "lamp-1", "state" => "off"}, version))
        _ -> Req.Test.json(conn, %{})
      end
    end)

    {:ok, _} = Principals.create("alice", ["author", "approve"])
    {:ok, _} = Principals.create("carol", ["approve_relax"])
    {:ok, _} = Principals.create("dana", ["restore"])

    contained = Jobs.enqueue(t, %{"device" => "lamp-1", "state" => "on"})
    :ok = Jobs.work()

    pending =
      t
      |> Jobs.enqueue(%{"device" => "lamp-2", "state" => "on"})
      |> Ecto.Changeset.change(status: "pending_approval", pending_transition: "handle")
      |> Repo.update!()

    Repo.insert!(%Corroboration{
      job_id: pending.id,
      transition: "handle",
      kind: "corroboration",
      name: "sentinel"
    })

    queued = Jobs.enqueue(t, %{"device" => "lamp-3", "state" => "on"})
    %{t: t, contained: Jobs.get(t.name, contained.id), pending: pending, queued: queued}
  end

  test "the list shows every run with its state, the action in flight and the gate", %{
    conn: conn,
    contained: c,
    pending: p,
    queued: q
  } do
    {:ok, view, _} = live(conn, ~p"/admin/runs")
    assert has_element?(view, "#runs")
    assert has_element?(view, "#run-#{c.id}", "contained")
    assert has_element?(view, "#run-#{q.id}", "queued")
    assert has_element?(view, "#run-#{p.id}", "pending_approval")
    assert has_element?(view, "#run-#{p.id}", "handle")
    assert has_element?(view, "#run-#{p.id}", "1/2")
    assert has_element?(view, "#run-#{c.id} a[href='/admin/runs/#{c.id}']")
  end

  test "the gate counts are live on both pages (review)", %{conn: conn, t: t, pending: p} do
    {:ok, index, _} = live(conn, ~p"/admin/runs")
    {:ok, show, _} = live(conn, ~p"/admin/runs/#{p.id}")
    {:ok, _} = Jobs.corroborate(t.name, p.id, "edr")
    assert render(index) =~ "2/2"
    assert has_element?(show, "#gate", "2/2")
    assert has_element?(show, "#corroborations", "edr")
  end

  test "the list is live: a new run appears", %{conn: conn, t: t} do
    {:ok, view, _} = live(conn, ~p"/admin/runs")
    job = Jobs.enqueue(t, %{"device" => "lamp-9", "state" => "on"})
    assert render(view) =~ "run-#{job.id}"
  end

  test "approving a relax from the page as carol journals it; alice is refused", %{
    conn: conn,
    pending: p
  } do
    {:ok, view, _} = live(conn, ~p"/admin/runs/#{p.id}")
    assert has_element?(view, "#entries")
    assert has_element?(view, "#corroborations", "sentinel")

    view |> element("#principal-form") |> render_change(%{principal: %{name: "alice"}})
    assert has_element?(view, "#approve-relax[disabled]")
    # the context refuses regardless of what the page shows
    assert {:error, :forbidden} = Jobs.approve_relax(p, "alice")

    view |> element("#principal-form") |> render_change(%{principal: %{name: "carol"}})
    view |> element("#approve-relax") |> render_click()
    assert %Job{relax_approved_by: "carol"} = Repo.get!(Job, p.id)
    assert Enum.any?(Journal.for_job(p.id), &(&1.topic == "run.relax_approved"))
    assert has_element?(view, "#gate", "carol")
  end

  test "restoring a contained run from the page as dana with a reason; alice has no restore form",
       %{conn: conn, contained: c, t: t} do
    {:ok, view, _} = live(conn, ~p"/admin/runs/#{c.id}")
    view |> element("#principal-form") |> render_change(%{principal: %{name: "alice"}})
    refute has_element?(view, "#restore-form")

    view |> element("#principal-form") |> render_change(%{principal: %{name: "dana"}})
    assert has_element?(view, "#restore-form")

    html =
      view
      |> element("#restore-form")
      |> render_submit(%{restore: %{reason: "false positive confirmed by the owner"}})

    assert html =~ "restored"
    assert %Job{status: "restored", restored_by: "dana"} = Jobs.get(t.name, c.id)
    assert has_element?(view, "#entries", "run.restored")
  end
end
