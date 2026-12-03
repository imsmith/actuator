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

    Actuator.Repo.update!(Ecto.Changeset.change(job, status: "pending_approval"))

    assert %{"status" => "corroborated", "corroborations" => 1, "required" => 2} =
             json_response(post(conn, ~p"/t/#{t.name}", body), 200)

    assert [%{topic: "run.corroborated", event: %{"data" => %{"caller" => "sentinel"}}}] =
             Enum.filter(Actuator.Journal.for_job(job.id), &(&1.topic == "run.corroborated"))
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
