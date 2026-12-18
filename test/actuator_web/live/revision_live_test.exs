defmodule ActuatorWeb.RevisionLiveTest do
  use ActuatorWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Actuator.{Repo, Versions, YangModules}
  alias Actuator.Authoring.{Catalog, Session}

  @source """
  # Hall lights

  Keep the hall safe.

  ```trigger
  device: device-id
  state: lamp-state
  ```

  ```action change
  fire lamp setState
  snapshot getDevice
  effect tighten
  id: $device
  ```

  ```scenarios
  every-action-fires
  ```
  """

  setup do
    catalog = Catalog.load(Catalog.default_path())

    {:ok, draft} =
      Session.accept(Session.evaluate(@source, catalog), "hall", catalog, author: "alice")

    {:ok, _} = Actuator.Principals.create("bob", ["approve"])
    {:ok, approved} = Versions.approve(draft, "bob")
    {:ok, _} = Versions.deploy(approved)
    %{version: Versions.get!(draft.id) |> Repo.preload(:transducer)}
  end

  test "reopen a deployment, rename an input, and reopen the new draft", %{conn: conn, version: v} do
    assert v.workbench_source == @source

    Req.Test.stub(Actuator.Channel.Client, fn conn ->
      conn |> Plug.Conn.put_resp_header("x-actuator-cursor", "0") |> Req.Test.json([])
    end)

    {:ok, deployments, _} = live(conn, ~p"/admin/deployments")

    assert has_element?(
             deployments,
             "#open-version-#{v.id}[href='/admin/authoring?version=#{v.id}']"
           )

    original = YangModules.get_by_name("hall-lights")
    {:ok, view, _} = live(conn, ~p"/admin/authoring?version=#{v.id}")
    assert has_element?(view, "#version-origin", "deployed v1")
    assert has_element?(view, "#view-telemetry[aria-pressed=true]")
    assert has_element?(view, "#authoring-name[value=hall]")
    view |> form("#repl-form", console: %{line: "rename device room"}) |> render_submit()
    assert has_element?(view, "#version-origin", "unsaved changes")
    view |> form("#authoring-accept-form") |> render_submit()
    assert_redirect(view, ~p"/admin/deployments")
    assert [draft, previous] = Versions.list(v.transducer)
    assert draft.status == "draft"
    assert previous.status == "deployed"
    assert previous.workbench_source == @source
    assert YangModules.get_by_name("hall-lights") == original
    assert draft.source =~ "yang import hall-lights-"
    {:ok, next, _} = live(conn, ~p"/admin/authoring?version=#{draft.id}")
    assert has_element?(next, "#authoring-source", "id: $room")
    assert has_element?(next, "#yang-editor", "leaf room")
    assert has_element?(next, "#version-origin", "draft v2")
  end

  test "old versions recover from bindings, YANG, prose and scenarios", %{conn: conn, version: v} do
    Repo.update!(Ecto.Changeset.change(v, workbench_source: nil))
    {:ok, view, _} = live(conn, ~p"/admin/authoring?version=#{v.id}")
    assert has_element?(view, "#version-origin", "recovered")
    assert has_element?(view, "#authoring-source", "Keep the hall safe.")
    assert has_element?(view, "#authoring-source", "snapshot getDevice")
    assert has_element?(view, "#authoring-source", "Then every action fires")
    refute has_element?(view, "#authoring-accept[disabled]")
  end
end
