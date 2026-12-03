defmodule ActuatorWeb.TransducerControllerTest do
  use ActuatorWeb.ConnCase, async: true

  import Actuator.TransducersFixtures
  alias Actuator.Jobs

  setup %{conn: conn} do
    t = transducer_fixture()
    %{conn: authed(conn, caller_token(t, "sentinel")), transducer: t, raw: conn}
  end

  test "404 for a transducer that is missing or disabled", %{conn: conn, raw: raw} do
    assert json_response(post(conn, ~p"/t/ghost", %{}), 404)["error"] =~ "ghost"
    off = transducer_fixture(%{enabled: false})
    # another transducer's credential is refused before the disabled state shows
    assert json_response(post(conn, ~p"/t/#{off.name}", %{}), 401)
    assert json_response(post(authed(raw, caller_token(off)), ~p"/t/#{off.name}", %{}), 404)
    assert json_response(get(conn, ~p"/t/#{off.name}/jobs/1"), 404)
  end

  test "queues a job, points at it, and reports its outcome", %{conn: conn, transducer: t} do
    conn = post(conn, ~p"/t/#{t.name}", %{"device" => "lamp-1", "state" => "on"})

    assert %{"status" => "queued", "job" => id, "place" => "inbox", "href" => href} =
             json_response(conn, 202)

    assert href == "/t/#{t.name}/jobs/#{id}"
    assert get_resp_header(conn, "location") == [href]

    assert %{"status" => "queued", "code" => nil} = json_response(get(conn, href), 200)

    :ok = Jobs.work()

    assert %{"status" => "contained", "code" => 200, "result" => %{"marking" => marking}} =
             json_response(get(conn, href), 200)

    assert marking["done"] == [%{"device" => "lamp-1", "state" => "on"}]
  end

  test "exports a job's journal as a CloudEvents batch", %{conn: conn, transducer: t} do
    conn = post(conn, ~p"/t/#{t.name}", %{"device" => "lamp-1"})
    %{"job" => id} = json_response(conn, 202)
    :ok = Actuator.Jobs.work()
    conn = get(build_conn(), ~p"/t/#{t.name}/jobs/#{id}/journal")
    assert ["application/cloudevents-batch+json" <> _] = get_resp_header(conn, "content-type")
    events = Jason.decode!(conn.resp_body)
    assert Enum.map(events, & &1["type"]) |> List.first() == "org.actuator.run.accepted"
    assert {:ok, %{gaps: 0}} = Actuator.Journal.Export.verify(events)
  end

  test "answers 503 and queues nothing when the journal cannot be written", %{
    conn: conn,
    transducer: t
  } do
    Actuator.Repo.query!("DROP TABLE journal")
    conn = post(conn, ~p"/t/#{t.name}", %{"device" => "lamp-1"})
    assert json_response(conn, 503)["error"] =~ "journal"
    assert ["5"] = get_resp_header(conn, "retry-after")
    assert Actuator.Jobs.recent(t) == []
  end

  test "a typed confirmation is routed by job id; detections still queue", %{
    conn: conn,
    transducer: t
  } do
    conn1 = post(conn, ~p"/t/#{t.name}", %{"device" => "lamp-1"})
    %{"job" => id} = json_response(conn1, 202)
    :ok = Actuator.Jobs.work()

    conn2 = post(conn, ~p"/t/#{t.name}", %{"type" => "confirmation", "job" => id})
    assert %{"status" => "confirmed", "job" => ^id} = json_response(conn2, 200)

    conn3 = post(conn, ~p"/t/#{t.name}", %{"type" => "confirmation", "job" => id})
    assert json_response(conn3, 409)["error"] =~ "already"

    conn4 = post(conn, ~p"/t/#{t.name}", %{"type" => "confirmation", "job" => 99_999})
    assert json_response(conn4, 404)

    conn6 = post(conn, ~p"/t/#{t.name}", %{"type" => "confirmation"})
    assert json_response(conn6, 400)["error"] =~ "job"

    conn7 =
      post(conn, ~p"/t/#{t.name}", %{"type" => "confirmation", "job" => %{"a" => 1}})

    assert json_response(conn7, 400)["error"] =~ "job"
    assert length(Actuator.Jobs.recent(t)) == 1

    conn5 = get(build_conn(), ~p"/t/#{t.name}/mttc")
    assert %{"confirmed" => 1, "mttc_s" => s} = json_response(conn5, 200)
    assert is_number(s)
  end

  test "a detection without a credential, or with another transducer's, is 401 and journaled", %{
    raw: raw,
    transducer: t
  } do
    assert json_response(post(raw, ~p"/t/#{t.name}", %{"device" => "x"}), 401) == %{
             "error" => "unauthorized"
           }

    other_token = caller_token(transducer_fixture())

    assert json_response(
             authed(raw, other_token) |> post(~p"/t/#{t.name}", %{"device" => "x"}),
             401
           )

    assert [%{event: %{"data" => %{"reason" => "401"}}} | _] = rejected_entries(t.name)
    assert Actuator.Jobs.recent(t) == []
  end

  test "an accepted detection records its caller", %{conn: conn, transducer: t} do
    %{"job" => id} = json_response(post(conn, ~p"/t/#{t.name}", %{"device" => "x"}), 202)
    assert %{caller: "sentinel"} = Actuator.Jobs.get(t.name, id)

    assert Enum.any?(
             Actuator.Journal.for_job(id),
             &(&1.topic == "run.accepted" and &1.event["data"]["caller"] == "sentinel")
           )

    assert json_response(get(conn, ~p"/t/#{t.name}/jobs/#{id}"), 200)["caller"] == "sentinel"
  end

  test "a confirmation needs the credential too", %{conn: conn, raw: raw, transducer: t} do
    %{"job" => id} = json_response(post(conn, ~p"/t/#{t.name}", %{"device" => "x"}), 202)
    :ok = Actuator.Jobs.work()

    assert json_response(
             post(raw, ~p"/t/#{t.name}", %{"type" => "confirmation", "job" => id}),
             401
           )

    assert json_response(
             post(conn, ~p"/t/#{t.name}", %{"type" => "confirmation", "job" => id}),
             200
           )
  end

  test "a missing transducer is 404 even without a credential", %{raw: raw} do
    assert json_response(post(raw, ~p"/t/nope", %{}), 404)
  end
end
