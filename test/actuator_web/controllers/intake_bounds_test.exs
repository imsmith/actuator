defmodule ActuatorWeb.IntakeBoundsTest do
  use ActuatorWeb.ConnCase, async: false

  import Actuator.TransducersFixtures

  alias Actuator.Jobs

  setup %{conn: conn} do
    t = transducer_fixture()
    %{conn: authed(conn, caller_token(t, "sentinel")), transducer: t}
  end

  test "a body over the configured limit is 413 and journaled", %{conn: conn, transducer: t} do
    limit = Application.fetch_env!(:actuator, :listener_body_limit)
    conn = post(conn, ~p"/t/#{t.name}", %{"blob" => String.duplicate("x", limit + 1)})
    assert json_response(conn, 413)["error"] =~ "#{limit} bytes"
    assert Jobs.recent(t) == []
    assert [%{event: %{"data" => %{"reason" => "413"}}} | _] = rejected_entries(t.name)
  end

  test "a declared content-length over the limit is refused before the body is read", %{
    conn: conn,
    transducer: t
  } do
    limit = Application.fetch_env!(:actuator, :listener_body_limit)

    conn =
      conn
      |> put_req_header("content-length", "#{limit + 1}")
      |> post(~p"/t/#{t.name}", %{"x" => 1})

    assert json_response(conn, 413)
  end

  test "a full queue answers 503 with retry-after and queues nothing", %{
    conn: conn,
    transducer: t
  } do
    old = Application.get_env(:actuator, :queue_capacity)
    on_exit(fn -> Application.put_env(:actuator, :queue_capacity, old) end)
    Application.put_env(:actuator, :queue_capacity, 1)

    Jobs.enqueue(t, %{"first" => true})
    assert Jobs.queue_full?()

    conn = post(conn, ~p"/t/#{t.name}", %{"second" => true})
    assert json_response(conn, 503)["error"] == "queue full"
    assert get_resp_header(conn, "retry-after") == ["5"]
    assert [%{token: %{"first" => true}}] = Jobs.recent(t)

    assert [%{event: %{"data" => %{"reason" => "503", "caller" => "sentinel"}}} | _] =
             rejected_entries(t.name)
  end
end
