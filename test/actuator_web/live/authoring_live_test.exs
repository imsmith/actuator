defmodule ActuatorWeb.AuthoringLiveTest do
  use ActuatorWeb.ConnCase
  import Phoenix.LiveViewTest

  test "renders the projection of the starting document", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring")
    assert has_element?(view, "#authoring-source")
    assert has_element?(view, "#authoring-net-diagram")
    assert has_element?(view, "#authoring-simulation", "/devices/example-device/state")
    refute has_element?(view, "#authoring-diagnostics li")
  end

  test "an edit re-derives the projection", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring")
    view |> element("#authoring-source-form") |> render_change(%{"source" => "# Nothing\n"})
    assert has_element?(view, "#authoring-diagnostics", "no trigger block")
    refute has_element?(view, "#authoring-simulation", "/devices")
  end

  test "tabs switch the visible pane", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring")
    view |> element("#authoring-tabs button[phx-value-id=yang]") |> render_click()
    assert has_element?(view, "#authoring-yang:not([hidden])", "container trigger")
  end

  test "accepting the starting document creates the transducer and navigates to it", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring")

    view
    |> form("#authoring-accept-form", accept: %{name: "lights"})
    |> render_submit()

    transducer = Actuator.Transducers.get_by_name("lights")
    assert transducer
    {path, %{"info" => "Accepted lights as draft version 1."}} = assert_redirect(view)
    assert path == ~p"/admin/transducers/#{transducer}"
  end

  test "the starting document simulates a snapshot and a reversal", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring")
    assert has_element?(view, "#authoring-simulation", "snapshot")
    assert has_element?(view, "#authoring-simulation", "reversal")
    assert has_element?(view, "#authoring-templates", "tighten")
  end
end
