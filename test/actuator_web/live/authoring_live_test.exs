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
    assert path == ~p"/admin/deployments"
  end

  test "the starting document simulates a snapshot and a reversal", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring")
    assert has_element?(view, "#authoring-simulation", "snapshot")
    assert has_element?(view, "#authoring-simulation", "reversal")
    assert has_element?(view, "#authoring-templates", "tighten")
  end

  test "the scenarios, dry run and drawings tabs show the session's verification", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring")

    assert has_element?(
             view,
             "#authoring-scenarios",
             "Every action fires on the sample detection"
           )

    assert has_element?(view, "#authoring-scenarios", "passed")
    assert has_element?(view, "#scenario-vocabulary", "When the version runs")
    assert has_element?(view, "#authoring-dry-run", "PUT /devices/example-device/state")
    assert has_element?(view, "#authoring-context-map svg")
    refute has_element?(view, "#authoring-accept[disabled]")
  end

  test "choosing an action to fail shows its reversal", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring")
    view |> element("#dry-run-form") |> render_change(%{"dry_run" => %{"fail" => "set"}})
    assert has_element?(view, "#authoring-dry-run", "409")
    assert has_element?(view, "#authoring-dry-run", "failed")
  end

  test "a failing scenario disables Accept and says why", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring")

    broken =
      "# Lights\n\n```trigger\ndevice: device-id\nstate: lamp-state\n```\n\n```action set\nfire lamp setState\nsnapshot getDevice\neffect tighten\nid: $device\n```\n\n```scenario Never\nWhen the version runs\nThen set does not fire\n```\n"

    view |> element("#authoring-source-form") |> render_change(%{"source" => broken})
    assert has_element?(view, "#authoring-scenarios", "Never")
    assert has_element?(view, "#authoring-scenarios", "failed")
    assert has_element?(view, "#authoring-accept[disabled]")
    assert has_element?(view, "#authoring-accept[title*='scenario Never']")
  end
end
