defmodule ActuatorWeb.WorkbenchLiveTest do
  use ActuatorWeb.ConnCase
  import Phoenix.LiveViewTest

  defp value(view, selector) do
    view |> element(selector) |> render() |> LazyHTML.from_fragment() |> LazyHTML.text()
  end

  defp command(view, line),
    do: view |> form("#repl-form", console: %{line: line}) |> render_submit()

  test "console runs, injects failures, updates bindings and clears history", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring?demo=two-lamps")
    command(view, "fail second")
    assert has_element?(view, "#repl-history", "409")
    assert has_element?(view, "#run-trace[data-outcome=reversed]")
    command(view, "rename device hallway")
    assert has_element?(view, "#yang-editor", "leaf hallway")
    assert has_element?(view, "#authoring-source", "id: $hallway")
    command(view, ~s(run {"hallway":"a","other":"b","state":"on"}))
    assert has_element?(view, "#repl-history", "/devices/a/state")
    assert has_element?(view, "#run-trace[data-outcome=contained]", "/devices/b/state")
    command(view, "clear")
    refute has_element?(view, "#repl-history > div")
  end

  test "editing a YANG leaf updates policy, including an implicit binding", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring")
    text = value(view, "#yang-editor") |> String.replace("leaf state ", "leaf desired ")
    view |> form("#edit-yang", model: %{text: text}) |> render_submit()
    refute has_element?(view, "#edit-yang [role=alert]")
    assert has_element?(view, "#authoring-source", "state: $desired")
    assert has_element?(view, "#trial_body", "desired")
    view |> form("#edit-yang", model: %{text: "module {"}) |> render_submit()
    assert has_element?(view, "#edit-yang [role=alert]")
    assert has_element?(view, "#authoring-source", "state: $desired")
  end

  test "graph controls reorder steps and a custom CPN edit updates the graph", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring?demo=two-lamps")
    view |> element("#earlier-1") |> render_click()
    assert has_element?(view, "#net-editor", "after-second")
    assert has_element?(view, "#run-trace li:first-child", "second")
    text = value(view, "#net-editor") |> String.replace("after-second", "verified")
    view |> form("#edit-net", model: %{text: text}) |> render_submit()
    assert has_element?(view, "#authoring-net-svg-place-verified")
    assert has_element?(view, "#authoring-source", "```cpn")
    view |> element("#derive-net") |> render_click()
    assert has_element?(view, "#authoring-net-svg-place-after-second")
    refute has_element?(view, "#authoring-source", "```cpn")
  end

  test "pane choices are independent and flow ribbons follow the bindings", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring?demo=two-lamps")

    for tab <- ~w(api policy calls flow) do
      view |> element("#view-#{tab}") |> render_click()
    end

    for tab <- ~w(api policy calls flow) do
      assert has_element?(view, "#view-#{tab}[aria-pressed=true]")
    end

    assert has_element?(view, "#information-flow:not([hidden]) #binding-sankey")
    assert has_element?(view, "#binding-sankey title", "device → first → lamp · setState / id")

    view
    |> form("#edit-intent", intent: %{text: "Keep the two rooms in sync."})
    |> render_submit()

    assert has_element?(view, "#authoring-source", "Keep the two rooms in sync.")
    assert has_element?(view, "#authoring-source", "fire lamp setState")
    view |> element("#view-remote") |> render_click()
    assert has_element?(view, "#remote-api:not([hidden])", "setState")
    assert has_element?(view, "#view-flow[aria-pressed=true]")
  end

  test "selecting a transition edits just that action and updates the flow", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring?demo=two-lamps")
    view |> element("#authoring-net-svg-transition-second") |> render_click()
    assert has_element?(view, "#step_body", "id: $other")
    body = value(view, "#step_body") <> "\nstate: \"off\""
    view |> form("#edit-step", step: %{body: body}) |> render_submit()
    assert has_element?(view, "#binding-sankey title", ~s("off" → second))
    assert has_element?(view, "#run-trace li:nth-child(2)", ~s({"state":"off"}))
    assert has_element?(view, "#run-trace li:first-child", ~s({"state":"on"}))
    view |> element("#fail-step") |> render_click()
    assert has_element?(view, "#authoring-net-svg-transition-second[data-failed=true]")
    assert has_element?(view, "#run-trace[data-outcome=reversed]")
  end

  test "listener telemetry excludes rehearsals", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring?demo=two-lamps")
    view |> form("#authoring-accept-form", accept: %{name: "rehearsal-only"}) |> render_change()
    command(view, "run")
    view |> element("#view-telemetry") |> render_click()
    render_async(view)
    assert has_element?(view, "#api-telemetry:not([hidden])", "No recorded events")
    refute has_element?(view, "#listener-runs > details")
  end

  test "telemetry retains distinct events, exposes their envelopes and refreshes in place", %{
    conn: conn
  } do
    for topic <- ["action.request", "action.response"] do
      Actuator.Journal.record!(%{
        topic: topic,
        transducer: "stream-history",
        data: %{"transition" => "first"}
      })
    end

    {:ok, view, _} = live(conn, ~p"/admin/authoring?demo=two-lamps")
    view |> form("#authoring-accept-form", accept: %{name: "stream-history"}) |> render_change()
    view |> element("#view-telemetry") |> render_click()
    render_async(view)
    assert has_element?(view, "#listener-runs details:first-child summary", "action.response")
    assert has_element?(view, "#listener-runs details:nth-child(2) summary", "action.request")
    assert has_element?(view, "#listener-runs pre", "correlation_id")

    Actuator.Journal.record!(%{
      topic: "listener.rejected",
      transducer: "stream-history",
      data: %{"reason" => "invalid"}
    })

    render_async(view)
    assert has_element?(view, "#listener-runs details:first-child summary", "listener.rejected")
    view |> element("#view-repl") |> render_click()

    refute Enum.any?(
             Registry.lookup(Comn.Events.Registry, {:actuator, "stream-history"}),
             fn {pid, _} ->
               pid == view.pid
             end
           )

    Actuator.Journal.record!(%{topic: "action.failed", transducer: "stream-history"})
    refute has_element?(view, "#listener-runs details", "action.failed")
    view |> element("#view-telemetry") |> render_click()
    assert has_element?(view, "#listener-runs details:first-child summary", "action.failed")
    refute has_element?(view, "#listener-runs details:nth-child(5)")
  end
end
