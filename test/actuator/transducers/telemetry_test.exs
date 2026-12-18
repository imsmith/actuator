defmodule Actuator.Transducers.TelemetryTest do
  use ActuatorWeb.ConnCase
  import Actuator.TransducersFixtures
  alias Comn.Events.EventStruct
  alias Actuator.{Events, Jobs, Journal}

  test "the listener, journal, transitions and outcomes publish Comn events", %{conn: conn} do
    t = transducer_fixture()
    name = t.name
    {:ok, _} = Events.subscribe()

    %{"job" => id} =
      post(authed(conn, caller_token(t)), ~p"/t/#{name}", %{"x" => 1}) |> json_response(202)

    correlation = to_string(id)

    assert_receive {:event, :actuator,
                    %EventStruct{
                      topic: "run.accepted",
                      id: event_id,
                      correlation_id: ^correlation
                    }}

    assert hd(Journal.for_job(id)).event["id"] == event_id

    assert_receive {:event, :actuator,
                    %EventStruct{
                      topic: "listener.accepted",
                      data: %{transducer: ^name, place: "inbox"}
                    }}

    :ok = Jobs.work()

    assert_receive {:event, :actuator,
                    %EventStruct{
                      topic: "transducer.fired",
                      correlation_id: ^correlation,
                      data: %{transition: "handle"}
                    }}

    assert_receive {:event, :actuator,
                    %EventStruct{topic: "job.finished", data: %{status: "contained", code: 200}}}

    related = Actuator.Events.recent(name) |> Enum.filter(&(&1["correlation_id"] == correlation))
    assert Enum.all?(related, &(&1["metadata"]["policy_version"] == 1))
    assert Enum.any?(related, &(&1["topic"] == "job.finished"))
    assert Enum.any?(related, &(&1["id"] == event_id))
    post(conn, ~p"/t/ghost", %{})

    assert_receive {:event, :actuator,
                    %EventStruct{
                      topic: "listener.rejected",
                      data: %{transducer: "ghost", reason: :not_enabled}
                    }}
  end
end
