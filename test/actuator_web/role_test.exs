defmodule ActuatorWeb.RoleTest do
  use ActuatorWeb.ConnCase, async: false

  import Actuator.TransducersFixtures

  setup do
    on_exit(fn -> Application.put_env(:actuator, :role, :both) end)
    :ok
  end

  defp authed(conn),
    do: put_req_header(conn, "authorization", "Bearer " <> Actuator.Channel.credential())

  test "runtime routes are 404 on an authoring node", %{conn: conn} do
    t = transducer_fixture()
    Application.put_env(:actuator, :role, :authoring)
    assert json_response(authed(conn) |> get(~p"/channel/versions"), 404)
    assert json_response(post(conn, ~p"/t/#{t.name}", %{"x" => 1}), 404)
    assert html_response(get(conn, ~p"/admin/transducers"), 404) =~ "not served"
    assert Actuator.Jobs.recent(t) == []
  end

  test "authoring routes are 404 on a runtime node, and everything serves on both", %{conn: conn} do
    Application.put_env(:actuator, :role, :runtime)
    assert html_response(get(conn, ~p"/admin/authoring"), 404) =~ "not served"
    assert html_response(get(conn, ~p"/admin/deployments"), 404) =~ "not served"
    assert html_response(get(conn, ~p"/admin/transducers"), 200)

    Application.put_env(:actuator, :role, :both)
    assert html_response(get(conn, ~p"/admin/authoring"), 200)
    assert html_response(get(conn, ~p"/admin/transducers"), 200)
  end

  test "live navigation cannot cross into routes the node does not serve", %{conn: conn} do
    import Phoenix.LiveViewTest
    Application.put_env(:actuator, :role, :runtime)
    {:ok, view, _} = live(conn, ~p"/admin/transducers")
    # Crossing live sessions is a full request, which the Role plug answers 404.
    assert {:error, {:redirect, %{to: to}}} = live_redirect(view, to: ~p"/admin/authoring")
    assert to =~ "/admin/authoring"
    assert html_response(get(conn, ~p"/admin/authoring"), 404) =~ "not served"
  end

  test "the role is read from config and defaults to both" do
    assert Actuator.role() == :both
    Application.put_env(:actuator, :role, :runtime)
    assert Actuator.role() == :runtime
  end
end
