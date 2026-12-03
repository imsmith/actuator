defmodule ActuatorWeb.CorroborationTest do
  use ActuatorWeb.ConnCase, async: false

  import Actuator.TransducersFixtures

  alias Actuator.Jobs

  setup %{conn: conn} do
    t = transducer_fixture()
    job = Jobs.enqueue(t, %{"x" => 1})
    %{conn: conn, t: t, job: job}
  end

  test "a corroboration is credentialed and answers the counts; a run that is not pending is 409",
       %{
         conn: conn,
         t: t,
         job: job
       } do
    body = %{"type" => "corroboration", "job" => job.id}
    assert json_response(post(conn, ~p"/t/#{t.name}", body), 401)

    conn = authed(conn, caller_token(t, "sentinel"))
    assert %{"error" => error} = json_response(post(conn, ~p"/t/#{t.name}", body), 409)
    assert error =~ "queued"
    assert json_response(post(conn, ~p"/t/#{t.name}", %{body | "job" => 99_999}), 404)

    Actuator.Repo.update!(
      Ecto.Changeset.change(job, status: "pending_approval", pending_transition: "handle")
    )

    assert %{"status" => "corroborated", "corroborations" => 1, "required" => 2} =
             json_response(post(conn, ~p"/t/#{t.name}", body), 200)

    assert [%{topic: "run.corroborated", event: %{"data" => %{"caller" => "sentinel"}}}] =
             Enum.filter(Actuator.Journal.for_job(job.id), &(&1.topic == "run.corroborated"))
  end

  test "with the journal down a corroboration is 503 and not counted (review)", %{
    conn: conn,
    t: t,
    job: job
  } do
    Actuator.Repo.update!(
      Ecto.Changeset.change(job, status: "pending_approval", pending_transition: "handle")
    )

    conn = authed(conn, caller_token(t, "sentinel"))
    Actuator.Repo.query!("DROP TABLE journal")
    body = %{"type" => "corroboration", "job" => job.id}
    assert json_response(post(conn, ~p"/t/#{t.name}", body), 503)
    assert Jobs.corroborations(job) == []
  end

  test "a corroboration for a missing transducer is 404 and a malformed job is 400 (review)", %{
    conn: conn,
    t: t
  } do
    assert json_response(post(conn, ~p"/t/ghost", %{"type" => "corroboration", "job" => 1}), 404)
    conn = authed(conn, caller_token(t, "sentinel"))

    assert json_response(
             post(conn, ~p"/t/#{t.name}", %{"type" => "corroboration", "job" => %{}}),
             400
           )

    assert json_response(post(conn, ~p"/t/#{t.name}", %{"type" => "corroboration"}), 400)
  end

  test "the listener document describes the message", %{conn: conn} do
    doc = json_response(get(conn, ~p"/t/openapi.json"), 200)
    [item | _] = Map.values(doc["paths"])

    titles =
      for s <-
            get_in(item, ["post", "requestBody", "content", "application/json", "schema", "anyOf"]),
          do: s["title"]

    assert "corroboration" in titles
  end
end
