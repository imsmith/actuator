defmodule ActuatorWeb.TransducerLiveTest do
  use ActuatorWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Actuator.ApiSpecsFixtures
  import Actuator.TransducersFixtures

  alias Actuator.{Jobs, Transducers}

  @create_attrs %{enabled: true, name: "new-one", source: valid_source(), entry_place: "inbox"}
  @update_attrs %{enabled: false, entry_place: "done"}
  @invalid_attrs %{name: "Bad Name", source: "cpn-spec 1.0\nplace a\n", entry_place: "a"}

  setup %{conn: conn}, do: %{conn: conn, transducer: transducer_fixture()}

  describe "Index" do
    test "lists transducers with status", %{conn: conn, transducer: transducer} do
      {:ok, view, _html} = live(conn, ~p"/admin/transducers")
      assert has_element?(view, "#transducers-#{transducer.id}", transducer.name)
      assert has_element?(view, "#transducers-#{transducer.id} [data-role=status]", "enabled")
    end

    test "saves a new transducer", %{conn: conn} do
      {:ok, index_live, _html} = live(conn, ~p"/admin/transducers")

      {:ok, form_live, _} =
        index_live
        |> element("header a", "New transducer")
        |> render_click()
        |> follow_redirect(conn)

      html = form_live |> form("#transducer-form", transducer: @invalid_attrs) |> render_change()
      assert html =~ "line 2: place &#39;a&#39; missing -type"
      assert html =~ "must be lowercase"

      {:ok, _show, html} =
        form_live
        |> form("#transducer-form", transducer: @create_attrs)
        |> render_submit()
        |> follow_redirect(conn)

      assert html =~ "Created new-one."
      assert Transducers.get_enabled("new-one")
    end

    test "dropping a valid file creates the transducer", %{conn: conn} do
      {:ok, form_live, _html} = live(conn, ~p"/admin/transducers/new")

      # The upload's progress callback creates the transducer and navigates away,
      # so the navigation comes back from render_upload itself.
      assert {:error, {:live_redirect, %{to: path}}} =
               form_live
               |> file_input("#transducer-form", :file, [
                 %{name: "Lights 2.tcl", content: valid_source()}
               ])
               |> render_upload("Lights 2.tcl")

      # Created at once, but activation is explicit: it starts disabled.
      assert %{name: "lights-2", entry_place: "inbox", enabled: false} =
               Transducers.get_by_name("lights-2")

      assert path == ~p"/admin/transducers/#{Transducers.get_by_name("lights-2")}"
    end

    test "dropping a file that does not validate fills the form instead", %{conn: conn} do
      {:ok, form_live, _html} = live(conn, ~p"/admin/transducers/new")
      broken = "cpn-spec 1.0\nplace a\n"

      form_live
      |> file_input("#transducer-form", :file, [%{name: "broken.tcl", content: broken}])
      |> render_upload("broken.tcl")

      assert has_element?(form_live, "#transducer_name[value=broken]")
      assert render(form_live) =~ "missing -type"
      assert Transducers.get_by_name("broken") == nil
    end

    test "reviews source, saves disabled by default, and enables explicitly", %{conn: conn} do
      {:ok, editor, _} = live(conn, ~p"/admin/transducers/new")
      refute has_element?(editor, "#transducer_enabled[checked]")
      assert has_element?(editor, "#save-transducer", "Save disabled")

      attrs = Map.delete(@create_attrs, :enabled)
      editor |> form("#transducer-form", transducer: attrs) |> render_change()
      assert has_element?(editor, "#source-preview-place-inbox", "ENTRY")
      assert has_element?(editor, "#listener-preview", "POST /t/new-one")
      refute Transducers.get_by_name("new-one")

      {:ok, detail, _} =
        editor
        |> form("#transducer-form", transducer: attrs)
        |> render_submit()
        |> follow_redirect(conn)

      refute has_element?(detail, "#inject-form")
      refute Transducers.get_by_name("new-one").enabled

      {:ok, editor, _} =
        detail |> element("#edit-workflow") |> render_click() |> follow_redirect(conn)

      editor |> form("#transducer-form", transducer: %{enabled: true}) |> render_change()
      assert has_element?(editor, "#save-transducer", "Save and enable")

      {:ok, detail, _} =
        editor
        |> form("#transducer-form", transducer: %{enabled: true})
        |> render_submit()
        |> follow_redirect(conn)

      assert Transducers.get_by_name("new-one").enabled
      assert has_element?(detail, "#inject-form")
    end

    test "updates and deletes", %{conn: conn, transducer: transducer} do
      {:ok, index_live, _html} = live(conn, ~p"/admin/transducers")

      {:ok, form_live, _} =
        index_live
        |> element("#transducers-#{transducer.id} a", "Edit")
        |> render_click()
        |> follow_redirect(conn)

      {:ok, _, html} =
        form_live
        |> form("#transducer-form", transducer: @update_attrs)
        |> render_submit()
        |> follow_redirect(conn)

      assert html =~ "Saved #{transducer.name}."
      assert Transducers.get_enabled(transducer.name) == nil

      {:ok, index_live, _html} = live(conn, ~p"/admin/transducers")
      index_live |> element("#transducers-#{transducer.id} button", "Delete") |> render_click()
      assert has_element?(index_live, "#delete-modal", "Delete #{transducer.name}?")
      index_live |> form("#delete-confirm", name: transducer.name) |> render_submit()
      refute has_element?(index_live, "#transducers-#{transducer.id}")
      refute has_element?(index_live, "#delete-modal")
    end
  end

  describe "Show" do
    test "queues a job from the form and follows it to its outcome", %{
      conn: conn,
      transducer: transducer
    } do
      {:ok, view, _html} = live(conn, ~p"/admin/transducers/#{transducer}")
      assert has_element?(view, "svg#net-diagram #net-diagram-place-inbox")
      assert has_element?(view, "svg#net-diagram #net-diagram-transition-handle")
      assert has_element?(view, "#jobs [data-role=status]", "enabled")
      assert render(view) =~ "No jobs yet."

      view |> form("#inject-form", inject: %{json: ~s({"device":"lamp-1"})}) |> render_submit()
      [job] = Jobs.recent(transducer)
      assert has_element?(view, "#job-#{job.id} [data-role=status]", "queued")

      :ok = Jobs.work()
      # the status change arrives over PubSub; render after it is processed
      assert render(view) =~ "contained"
      assert has_element?(view, "#job-#{job.id}", "lamp-1")
    end

    test "binds and unbinds a transition", %{conn: conn, transducer: transducer} do
      spec = api_spec_fixture(%{name: "lights"})
      {:ok, view, _html} = live(conn, ~p"/admin/transducers/#{transducer}")
      assert has_element?(view, "#bind-handle")

      view
      |> element("#bind-handle")
      |> render_submit(%{"transition" => "handle", "operation" => "#{spec.id}|setState"})

      assert has_element?(view, "#binding-handle", "lights:setState")
      assert [%{transition: "handle"}] = Actuator.Transducers.list_bindings(transducer)

      view |> element("#binding-handle a", "Unbind") |> render_click()
      assert has_element?(view, "#bind-handle")
      assert Actuator.Transducers.list_bindings(transducer) == []
    end

    test "rejects a non-object token", %{conn: conn, transducer: transducer} do
      {:ok, view, _html} = live(conn, ~p"/admin/transducers/#{transducer}")
      html = view |> form("#inject-form", inject: %{json: "[1,2]"}) |> render_submit()
      assert html =~ "Token must be a JSON object."
    end
  end

  describe "MTTC and journal" do
    test "the show page has the MTTC tile and a journal link per job", %{
      conn: conn,
      transducer: t
    } do
      job = Actuator.Jobs.enqueue(t, %{"device" => "lamp-1"})
      :ok = Actuator.Jobs.work()
      {:ok, view, _} = live(conn, ~p"/admin/transducers/#{t}")
      assert has_element?(view, "#mttc-tile")
      assert has_element?(view, "#job-#{job.id}-journal")
    end
  end

  describe "callers" do
    test "issues a credential, shows it once, lists and revokes", %{conn: conn} do
      t = transducer_fixture()
      {:ok, view, _} = live(conn, ~p"/admin/transducers/#{t}")
      view |> form("#caller-form", caller: %{name: "sentinel"}) |> render_submit()
      assert has_element?(view, "#caller-token")

      token =
        view
        |> element("#caller-token")
        |> render()
        |> LazyHTML.from_fragment()
        |> LazyHTML.text()
        |> String.trim()

      assert {:ok, _} = Actuator.Callers.authenticate(token, t)
      assert has_element?(view, "#callers", "sentinel")
      view |> element("#callers button", "Revoke") |> render_click()
      assert has_element?(view, "#callers", "revoked")
      assert :error = Actuator.Callers.authenticate(token, t)
    end
  end
end
