defmodule ActuatorWeb.AuthorLiveTest do
  use ActuatorWeb.ConnCase
  import Phoenix.LiveViewTest

  test "the home demo renders every pane as a buffer", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/author?demo=home")
    assert has_element?(view, "#buf-transcript[phx-hook=Buffer]")
    assert has_element?(view, "#buf-rule")
    assert has_element?(view, "#buf-model\\:home")
    assert has_element?(view, "#buf-model\\:avx-common")
    assert has_element?(view, "#buf-cpn")
    assert has_element?(view, "#buf-inbound-spec")
    assert has_element?(view, "#omni")
    assert has_element?(view, "#author-net svg")
    assert html =~ "urn:actuator:home#1"
  end

  test "saying a sentence with no target asks for one on the bus", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/author")

    view
    |> form("#omni", %{"text" => "when someone is there, turn on the lights"})
    |> render_submit()

    assert has_element?(view, "#bus", "no target")
  end

  test "an edit from a buffer runs the loop and pushes the buffers back", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/author?demo=home")

    rule =
      view
      |> element("#buf-rule")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.attribute("data-text")
      |> hd()

    new = String.replace(rule, ~s(?light "on"]), ~s(?light "off"]), global: false)
    render_hook(view, "edit", %{"buffer" => "rule", "text" => new, "caret" => 0})
    assert_push_event(view, "buffer", %{buffer: "cpn", text: cpn})
    assert cpn =~ ~s(state {"off"})
    assert has_element?(view, "#bus", "policies.0.acts.0.to")
  end

  test "a prompt line reaches the loop", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/author?demo=home")
    view |> form("#prompt-api", %{"line" => "/t/garage"}) |> render_submit()
    assert has_element?(view, "#bus", "/t/garage")
    assert has_element?(view, "#buf-model\\:garage")
  end

  test "tabs switch the visible buffer", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/author?demo=home")
    view |> element("#tabs-api button[phx-value-id=outbound]") |> render_click()
    assert has_element?(view, "#wrap-outbound:not([hidden])")
    assert has_element?(view, "#wrap-inbound[hidden]")
  end

  test "accept writes a draft version and navigates to deployments", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/author?demo=home")
    view |> form("#accept-form", %{"accept" => %{"author" => "alice"}}) |> render_submit()
    assert Actuator.Transducers.get_by_name("home")
    {path, %{"info" => msg}} = assert_redirect(view)
    assert path == ~p"/admin/deployments" and msg =~ "home"
  end

  test "accept with a failing projection stays and says why on the bus", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/author")
    view |> form("#accept-form", %{"accept" => %{"author" => "alice"}}) |> render_submit()
    assert has_element?(view, "#bus")
    refute Actuator.Transducers.get_by_name("untitled")
  end

  @garage_spec ~S'{"openapi":"3.0.0","info":{"title":"garage","version":"1"},"servers":[{"url":"http://garage"}],"paths":{"/door":{"put":{"operationId":"setDoor","responses":{"200":{"description":"ok"}}}}}}'

  test "a spec uploaded in the admin is a target in the author loop", %{conn: conn} do
    {:ok, _} = Actuator.ApiSpecs.upsert_content("garage", @garage_spec)
    {:ok, view, _} = live(conn, ~p"/author")

    assert has_element?(view, "#prompt-api-options option[value='target garage']")

    view |> form("#prompt-api", %{"pane" => "api", "line" => "target garage"}) |> render_submit()
    assert has_element?(view, "#author-head b", "garage")
  end

  test "a spec dropped on the api pane is stored and becomes the target", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/author")

    view
    |> file_input("#spec-upload", :spec, [
      %{name: "Shed Door.json", content: @garage_spec, type: "application/json"}
    ])
    |> render_upload("Shed Door.json")

    assert Actuator.ApiSpecs.get_by_name("shed-door")
    assert has_element?(view, "#author-head b", "shed-door")
    assert has_element?(view, "#prompt-api-options option[value='target shed-door']")
  end

  @shed_yang ~S'module shed { namespace "urn:shed"; prefix shd; typedef door { type enumeration { enum open; enum shut; } } }'

  test "a module stored in the admin is importable in the author loop", %{conn: conn} do
    {:ok, _} = Actuator.YangModules.upsert_source(@shed_yang)
    {:ok, view, _} = live(conn, ~p"/author")

    assert has_element?(view, "#prompt-model-untitled-options option[value='import shed']")

    view
    |> form("#prompt-model-untitled", %{"pane" => "model:untitled", "line" => "import shed"})
    |> render_submit()

    assert has_element?(view, "#buf-model\\:shed")
  end

  test "a module dropped on the model pane is stored and imported", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/author")

    view
    |> file_input("#module-upload", :module, [%{name: "shed.yang", content: @shed_yang}])
    |> render_upload("shed.yang")

    assert Actuator.YangModules.get_by_name("shed")
    assert has_element?(view, "#buf-model\\:shed")
    assert has_element?(view, "#bus", "import shed")
  end

  test "module NAME at the model prompt creates, stores and imports a new module", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/author")

    view
    |> form("#prompt-model-untitled", %{"pane" => "model:untitled", "line" => "module barn"})
    |> render_submit()

    assert Actuator.YangModules.get_by_name("barn")
    assert has_element?(view, "#buf-model\\:barn:not([data-readonly])")

    assert has_element?(view, "#tabs-model [aria-selected=true]", "barn.yang") or
             has_element?(view, "#bus", "module barn")
  end

  test "an imported module edited in place is stored and re-derived; a bad edit is refused", %{
    conn: conn
  } do
    {:ok, _} = Actuator.YangModules.upsert_source(@shed_yang)
    {:ok, view, _} = live(conn, ~p"/author")

    view
    |> form("#prompt-model-untitled", %{"pane" => "model:untitled", "line" => "import shed"})
    |> render_submit()

    edited = String.replace(@shed_yang, "enum shut;", "enum shut; enum ajar;")
    render_hook(view, "edit", %{"buffer" => "model:shed", "text" => edited, "caret" => 0})
    assert Actuator.YangModules.get_by_name("shed").source =~ "ajar"
    assert has_element?(view, "#bus", "shed edited")

    render_hook(view, "edit", %{"buffer" => "model:shed", "text" => "module shed {", "caret" => 0})

    assert_push_event(view, "buffer", %{buffer: "model:shed", lints: [_ | _]})
    assert Actuator.YangModules.get_by_name("shed").source =~ "ajar"
  end
end
