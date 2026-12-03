defmodule ActuatorWeb.IntakeDedupeTest do
  use ActuatorWeb.ConnCase, async: false

  import Actuator.TransducersFixtures, only: [caller_token: 2]

  alias Actuator.{Jobs, Principals, Repo, Transducers, Versions}
  alias Actuator.Authoring.{Catalog, Session}

  @fixtures Path.expand("../../support/fixtures/catalog", __DIR__)

  @lights """
  # Lights

  ```trigger
  id: detection-id
  device: device-id
  state: lamp-state
  ```

  ```action set
  fire lamp setState
  id: $device
  ```

  ```scenarios
  every-action-fires
  ```
  """

  setup %{conn: conn} do
    c = Catalog.load(@fixtures)
    {:ok, v} = Session.accept(Session.evaluate(@lights, c), "lights", c, author: "alice")
    {:ok, _} = Principals.create("bob", ["approve"])
    {:ok, v} = Versions.approve(v, "bob")
    {:ok, _} = Versions.deploy(v)
    t = Transducers.get_enabled("lights")
    %{conn: authed(conn, caller_token(t, "sentinel")), transducer: t}
  end

  @token %{"id" => "evt-1", "device" => "lamp-1", "state" => "on"}

  test "a repeated detection id within the window answers 200 with the existing run and starts nothing",
       %{conn: conn, transducer: t} do
    %{"job" => id} = json_response(post(conn, ~p"/t/lights", @token), 202)

    conn2 = post(conn, ~p"/t/lights", @token)
    assert %{"status" => "duplicate", "job" => ^id, "href" => href} = json_response(conn2, 200)
    assert href =~ "/t/lights/jobs/#{id}"
    assert [%{detection_id: "evt-1"}] = Jobs.recent(t)

    import Ecto.Query

    assert [%{job_id: ^id}] =
             Repo.all(from e in Actuator.Journal.Entry, where: e.topic == "run.duplicate")
  end

  test "after the window it is a new run", %{conn: conn, transducer: t} do
    %{"job" => id} = json_response(post(conn, ~p"/t/lights", @token), 202)
    Repo.query!("UPDATE jobs SET inserted_at = datetime('now', '-2 hours') WHERE id = ?", [id])
    assert %{"status" => "queued"} = json_response(post(conn, ~p"/t/lights", @token), 202)
    assert length(Jobs.recent(t)) == 2
  end
end
