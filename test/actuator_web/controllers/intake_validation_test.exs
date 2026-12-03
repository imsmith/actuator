defmodule ActuatorWeb.IntakeValidationTest do
  use ActuatorWeb.ConnCase, async: false

  import Actuator.TransducersFixtures, only: [caller_token: 2]

  alias Actuator.{Jobs, Principals, Transducers, Versions}
  alias Actuator.Authoring.{Catalog, Session}

  @fixtures Path.expand("../../support/fixtures/catalog", __DIR__)

  @two_lamps """
  # Two lamps

  ```trigger
  device: device-id
  other: device-id
  state: lamp-state
  ```

  ```action first
  fire lamp setState
  snapshot getDevice
  effect tighten
  id: $device
  ```

  ```action second
  fire lamp setState
  snapshot getDevice
  effect tighten
  id: $other
  ```

  ```scenarios
  every-action-fires
  ```
  """

  setup %{conn: conn} do
    c = Catalog.load(@fixtures)
    {:ok, v} = Session.accept(Session.evaluate(@two_lamps, c), "two-lamps", c, author: "alice")
    {:ok, _} = Principals.create("bob", ["approve"])
    {:ok, v} = Versions.approve(v, "bob")
    {:ok, _} = Versions.deploy(v)
    t = Transducers.get_enabled("two-lamps")
    %{conn: authed(conn, caller_token(t, "sentinel")), transducer: t}
  end

  test "the listener answers 422 with the violations and queues nothing", %{
    conn: conn,
    transducer: t
  } do
    conn = post(conn, ~p"/t/two-lamps", %{"device" => "lamp-1"})

    assert %{"error" => "invalid detection", "violations" => [_ | _] = v} =
             json_response(conn, 422)

    assert Enum.sort(Enum.map(v, & &1["field"])) == ["other", "state"]
    assert Jobs.recent(t) == []

    assert [%{event: %{"data" => data}} | _] = rejected_entries("two-lamps")
    assert %{"reason" => "422", "caller" => "sentinel"} = data
    assert Enum.sort(data["fields"]) == ["other", "state"]
    refute inspect(data) =~ "lamp-1"
  end

  test "a body that fits the data model is queued", %{conn: conn} do
    conn =
      post(conn, ~p"/t/two-lamps", %{"device" => "lamp-1", "other" => "lamp-2", "state" => "on"})

    assert %{"status" => "queued"} = json_response(conn, 202)
  end

  test "for_version names the module the net imports", %{transducer: t} do
    assert Actuator.DataModel.for_version(Versions.current(t)) =~ "module two-lamps"
  end
end
