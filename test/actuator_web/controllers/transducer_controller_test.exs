defmodule ActuatorWeb.TransducerControllerTest do
  use ActuatorWeb.ConnCase, async: true

  import Actuator.TransducersFixtures
  alias Actuator.Jobs

  setup %{conn: conn} do
    %{
      conn: put_req_header(conn, "authorization", "Bearer dev-token"),
      transducer: transducer_fixture()
    }
  end

  test "rejects a missing or wrong token", %{transducer: t} do
    conn = post(build_conn(), ~p"/t/#{t.name}", %{})
    assert json_response(conn, 401)["error"] == "unauthorized"

    conn =
      build_conn()
      |> put_req_header("authorization", "Bearer nope")
      |> post(~p"/t/#{t.name}", %{})

    assert json_response(conn, 401)
  end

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
end
