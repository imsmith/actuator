defmodule ActuatorWeb.ComposerLiveTest do
  use ActuatorWeb.ConnCase
  import Phoenix.LiveViewTest

  test "a caller supplies only the renamed input, fixed state stays in the policy", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/admin/authoring?spec=lamp&op=setState")
    assert has_element?(view, "#source-models", "leaf state")
    assert has_element?(view, "#source-models", "transition invoke")
    assert has_element?(view, "#compose-action", "enumeration")

    view
    |> form("#compose-action",
      build: %{
        policy: "lights-on",
        action: "light",
        field0: "room",
        fixed1: "on",
        snapshot: "getDevice",
        effect: "tighten"
      }
    )
    |> render_submit()

    assert has_element?(view, "#authoring-trigger:not([hidden])", "POST /t/lights-on")
    assert has_element?(view, "#authoring-yang", "leaf room")
    refute has_element?(view, "#authoring-yang", "leaf state")
    assert has_element?(view, "#authoring-net", "transition light")
    assert has_element?(view, "#download-trigger[download='lights-on.openapi.json']")
    view |> form("#try-trigger", trial: %{body: ~s({"room":"hall"})}) |> render_submit()
    assert has_element?(view, "#trigger-result", ~s(PUT /devices/hall/state {"state":"on"}))

    view
    |> form("#try-trigger", trial: %{body: ~s({"room":"hall","state":"off"})})
    |> render_submit()

    assert has_element?(view, "#trigger-result [role=alert]", "state")

    view
    |> form("#compose-action",
      build: %{
        action: "second",
        field0: "other",
        fixed1: "on",
        snapshot: "getDevice",
        effect: "tighten"
      }
    )
    |> render_submit()

    assert has_element?(view, "#authoring-net", "transition second")
    assert has_element?(view, "#authoring-yang", "leaf other")
    assert has_element?(view, "#authoring-yang", "leaf room")
    refute has_element?(view, "#authoring-accept[disabled]")
    view |> form("#authoring-accept-form") |> render_submit()
    assert_redirect(view, ~p"/admin/deployments")
    t = Actuator.Transducers.get_by_name("lights-on")
    assert is_nil(t.current_version_id)
    [version] = Actuator.Versions.list(t)
    bindings = Actuator.Transducers.list_bindings(version)
    assert length(bindings) == 2
    assert Enum.all?(bindings, &(Actuator.Transducers.Binding.slots_map(&1)["state"] == ~s("on")))
  end

  test "a stored API without operationId becomes a typed, testable trigger", %{conn: conn} do
    on_exit(fn -> Application.put_env(:actuator, :role, :both) end)
    Application.put_env(:actuator, :role, :authoring)

    source = """
    openapi: 3.0.3
    info: {title: Meter, version: '1'}
    servers: [{url: 'https://example.test'}]
    paths:
      /reading/{meter}:
        get:
          parameters:
            - {name: meter, in: path, required: true, schema: {type: integer}}
            - {name: raw, in: query, required: true, schema: {type: boolean}}
          responses: {'200': {description: OK}}
    """

    {:ok, start, _} = live(conn, ~p"/admin/authoring?spec=lamp")

    {:ok, upload, _} =
      start |> element("#import-openapi") |> render_click() |> follow_redirect(conn)

    upload
    |> file_input("#api_spec-form", :file, [%{name: "meter.yaml", content: source}])
    |> render_upload("meter.yaml")

    render_async(upload)
    {:ok, view, _} = upload |> form("#api_spec-form") |> render_submit() |> follow_redirect(conn)
    assert has_element?(view, "#pick_spec option[selected]", "meter")

    view
    |> form("#compose-action", build: %{policy: "read-meter", action: "read"})
    |> render_submit()

    assert has_element?(view, "#authoring-trigger", "POST /t/read-meter")
    view |> form("#try-trigger", trial: %{body: ~s({"meter":23,"raw":false})}) |> render_submit()
    assert has_element?(view, "#trigger-result", "GET /reading/23?raw=false")

    view
    |> form("#try-trigger", trial: %{body: ~s({"meter":"23","raw":false})})
    |> render_submit()

    assert has_element?(view, "#trigger-result [role=alert]", "integer")
  end
end
