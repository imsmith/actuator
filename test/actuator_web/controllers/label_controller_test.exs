defmodule ActuatorWeb.LabelControllerTest do
  use ActuatorWeb.ConnCase, async: false

  import Actuator.TransducersFixtures

  alias Actuator.{Principals, Versions}

  setup do
    on_exit(fn -> Application.put_env(:actuator, :role, :both) end)
    t = transducer_fixture()

    {:ok, v} =
      Versions.create_draft(
        t,
        verified(%{
          source: t.source,
          entry_place: t.entry_place,
          statement: "lights off when told"
        }),
        "alice"
      )

    {:ok, _} = Principals.create("bob", ["approve"])
    {:ok, v} = Versions.approve(v, "bob")
    %{v: v, t: t}
  end

  test "the decoder answers with the policy behind a label, 404 otherwise", %{
    conn: conn,
    v: v,
    t: t
  } do
    body = json_response(get(conn, ~p"/labels/#{v.label}"), 200)

    assert %{
             "label" => label,
             "transducer" => name,
             "version" => number,
             "statement" => "lights off when told",
             "author" => "alice",
             "approved_by" => "bob",
             "status" => "approved"
           } = body

    assert label == v.label and name == t.name and number == v.number
    assert json_response(get(conn, ~p"/labels/p-nope"), 404)
  end

  test "it is served on both roles", %{conn: conn, v: v} do
    Application.put_env(:actuator, :role, :authoring)
    assert json_response(get(conn, ~p"/labels/#{v.label}"), 200)
    Application.put_env(:actuator, :role, :runtime)
    assert json_response(get(conn, ~p"/labels/#{v.label}"), 200)
  end
end
