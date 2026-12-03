defmodule ActuatorWeb.TransducerControllerTest do
  use ActuatorWeb.ConnCase, async: true

  import Actuator.TransducersFixtures
  alias Actuator.Jobs

  setup %{conn: conn}, do: %{conn: conn, transducer: transducer_fixture()}

  test "404 for a transducer that is missing or disabled", %{conn: conn} do
    assert json_response(post(conn, ~p"/t/ghost", %{}), 404)["error"] =~ "ghost"
    off = transducer_fixture(%{enabled: false})
    assert json_response(post(conn, ~p"/t/#{off.name}", %{}), 404)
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

    assert %{"status" => "succeeded", "code" => 200, "result" => %{"marking" => marking}} =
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

    conn2 = post(build_conn(), ~p"/t/#{t.name}", %{"type" => "confirmation", "job" => id})
    assert %{"status" => "confirmed", "job" => ^id} = json_response(conn2, 200)

    conn3 = post(build_conn(), ~p"/t/#{t.name}", %{"type" => "confirmation", "job" => id})
    assert json_response(conn3, 409)["error"] =~ "already"

    conn4 = post(build_conn(), ~p"/t/#{t.name}", %{"type" => "confirmation", "job" => 99_999})
    assert json_response(conn4, 404)

    conn6 = post(build_conn(), ~p"/t/#{t.name}", %{"type" => "confirmation"})
    assert json_response(conn6, 400)["error"] =~ "job"

    conn7 =
      post(build_conn(), ~p"/t/#{t.name}", %{"type" => "confirmation", "job" => %{"a" => 1}})

    assert json_response(conn7, 400)["error"] =~ "job"
    assert length(Actuator.Jobs.recent(t)) == 1

    conn5 = get(build_conn(), ~p"/t/#{t.name}/mttc")
    assert %{"confirmed" => 1, "mttc_s" => s} = json_response(conn5, 200)
    assert is_number(s)
  end
end
