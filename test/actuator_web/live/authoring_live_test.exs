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

  test "PVE rehearsal opens the existing policy with distinct numeric guest IDs", %{conn: conn} do
    original = Application.fetch_env!(:actuator, Actuator.Authoring)
    on_exit(fn -> Application.put_env(:actuator, Actuator.Authoring, original) end)

    Application.put_env(
      :actuator,
      Actuator.Authoring,
      Keyword.put(original, :catalog_path, Path.expand("catalog"))
    )

    {:ok, view, _} = live(conn, ~p"/admin/authoring?demo=pve-quarantine")
    assert has_element?(view, "#formal-records", "pve.stopLxc")

    rule =
      view |> element("#anemos-editor") |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()

    edited = String.replace(rule, "actuator-repl", "restored-guest")
    view |> form("#edit-anemos", model: %{text: edited}) |> render_submit()
    assert has_element?(view, "#authoring-source", "restored-guest")
    assert has_element?(view, "#authoring-simulation", "restored-guest")

    view
    |> form("#edit-anemos", model: %{text: String.replace(edited, "stopLxc", "otherCall")})
    |> render_submit()

    assert has_element?(view, "#edit-anemos [role=alert]")
    assert has_element?(view, "#authoring-simulation", "/lxc/102/status/stop")
    assert has_element?(view, "#authoring-simulation", "/lxc/102/snapshot")
    assert has_element?(view, "#authoring-repl .sample", ~s("repl": 103))
    refute has_element?(view, "#authoring-diagnostics li")
  end

  test "an edit re-derives the projection", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring")
    view |> element("#authoring-source-form") |> render_change(%{"source" => "# Nothing\n"})
    assert has_element?(view, "#authoring-diagnostics", "no trigger block")
    refute has_element?(view, "#authoring-simulation", "/devices")
  end

  test "model editors share the workbench with the console and policy", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring")
    refute has_element?(view, "#authoring-tabs")
    assert has_element?(view, "#authoring-repl #repl-form")
    assert has_element?(view, "#authoring-net #net-editor")
    assert has_element?(view, "#authoring-document #authoring-source")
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

  test "the two-lamp example reverses only completed changes and clears stale failures", %{
    conn: conn
  } do
    {:ok, view, _} = live(conn, ~p"/admin/authoring?demo=two-lamps")

    assert has_element?(
             view,
             "#authoring-dry-run:not([hidden]) #run-trace[data-outcome=contained]"
           )

    assert has_element?(view, "#run-trace li", "example-other")
    refute has_element?(view, "#authoring-accept[disabled]")

    view |> form("#dry-run-form", dry_run: %{fail: "second"}) |> render_change()
    assert has_element?(view, "#run-trace[data-outcome=reversed] li[data-state=failed]", "409")
    assert has_element?(view, "#run-trace li[data-state=restored]", "Restore first")
    refute has_element?(view, "#run-trace li[data-state=restored]", "Restore second")

    view |> form("#dry-run-form", dry_run: %{fail: "first"}) |> render_change()
    assert has_element?(view, "#run-trace[data-outcome=failed]")
    refute has_element?(view, "#run-trace li[data-state=restored]")
    view |> element("#authoring-source-form") |> render_change(%{"source" => "# Empty"})
    assert has_element?(view, "#studio-issue")
    refute has_element?(view, "#run-trace li[data-state=failed]")
  end
end
