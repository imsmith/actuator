defmodule ActuatorWeb.ApiSpecLiveTest do
  use ActuatorWeb.ConnCase, async: true

  import Phoenix.LiveViewTest
  import Actuator.ApiSpecsFixtures

  @create_attrs %{name: "ping", source: valid_json(), base_url: "http://ping.local"}
  @invalid_attrs %{name: "Bad", source: "{\"info\": {}}"}

  setup %{conn: conn}, do: %{conn: conn, api_spec: api_spec_fixture()}

  test "lists specs with operation counts", %{conn: conn, api_spec: spec} do
    {:ok, view, _} = live(conn, ~p"/admin/api_specs")
    assert has_element?(view, "#api_specs-#{spec.id}", spec.name)
    assert has_element?(view, "#api_specs-#{spec.id} td", "2")
  end

  test "creates a spec after showing validation errors", %{conn: conn} do
    {:ok, index_live, _} = live(conn, ~p"/admin/api_specs")

    {:ok, form_live, _} =
      index_live |> element("header a", "New API spec") |> render_click() |> follow_redirect(conn)

    html = form_live |> form("#api_spec-form", api_spec: @invalid_attrs) |> render_change()
    assert html =~ "missing openapi version"

    {:ok, _, html} =
      form_live
      |> form("#api_spec-form", api_spec: @create_attrs)
      |> render_submit()
      |> follow_redirect(conn)

    assert html =~ "Created ping."
  end

  test "uploading a file fills source", %{conn: conn} do
    {:ok, form_live, _html} = live(conn, ~p"/admin/api_specs/new")

    form_live
    |> file_input("#api_spec-form", :file, [%{name: "ping.json", content: valid_json()}])
    |> render_upload("ping.json")

    render_async(form_live)
    assert has_element?(form_live, "#api_spec_source", "ping")
    assert has_element?(form_live, "#api_spec_name[value=ping]")
  end

  test "show lists operations", %{conn: conn, api_spec: spec} do
    {:ok, view, _} = live(conn, ~p"/admin/api_specs/#{spec}")
    assert has_element?(view, "#op-setState", "put")
    assert has_element?(view, "#op-listDevices")
  end

  test "deletes from the index", %{conn: conn, api_spec: spec} do
    {:ok, view, _} = live(conn, ~p"/admin/api_specs")
    view |> element("#api_specs-#{spec.id} button", "Delete") |> render_click()
    view |> form("#delete-confirm", name: "wrong") |> render_submit()
    assert has_element?(view, "#api_specs-#{spec.id}")
    view |> form("#delete-confirm", name: spec.name) |> render_submit()
    refute has_element?(view, "#api_specs-#{spec.id}")
  end

  test "the form takes a secret name and value and the show page says it is held", %{conn: conn} do
    {:ok, form_live, _} = live(conn, ~p"/admin/api_specs/new")

    {:ok, _show, html} =
      form_live
      |> form("#api_spec-form",
        api_spec:
          Map.merge(@create_attrs, %{secret_name: "fw-token", secret_value: "Bearer s3cret"})
      )
      |> render_submit()
      |> follow_redirect(conn)

    refute html =~ "s3cret"
    spec = Actuator.ApiSpecs.get_by_name(@create_attrs.name)
    {:ok, _show, html} = live(conn, ~p"/admin/api_specs/#{spec}")
    assert html =~ "fw-token"
    assert html =~ "held"
  end

  test "a secret value is not echoed back after a validation error", %{conn: conn} do
    {:ok, form_live, _} = live(conn, ~p"/admin/api_specs/new")

    html =
      form_live
      |> form("#api_spec-form",
        api_spec: %{
          name: "BAD NAME",
          source: "",
          secret_name: "fw",
          secret_value: "Bearer s3cret"
        }
      )
      |> render_change()

    refute html =~ "s3cret"
  end

  test "a large spec uploads, is not echoed into the textarea, and saves whole", %{conn: conn} do
    big = large_json(400_000)
    assert byte_size(big) > 300_000
    {:ok, form_live, _html} = live(conn, ~p"/admin/api_specs/new")

    form_live
    |> file_input("#api_spec-form", :file, [%{name: "cloud.json", content: big}])
    |> render_upload("cloud.json")

    render_async(form_live)
    refute has_element?(form_live, "#api_spec_source")
    assert has_element?(form_live, "#api_spec-source-summary", "operations")
    assert has_element?(form_live, "#api_spec_name[value=cloud]")

    {:ok, _, html} =
      form_live
      |> form("#api_spec-form", api_spec: %{name: "cloud"})
      |> render_submit()
      |> follow_redirect(conn)

    assert html =~ "Created cloud."
    assert Actuator.ApiSpecs.get_by_name("cloud").source == big
  end

  test "editing a large spec keeps its source without rendering it", %{conn: conn} do
    big = large_json(400_000)
    spec = api_spec_fixture(%{name: "big", source: big})
    {:ok, form_live, _} = live(conn, ~p"/admin/api_specs/#{spec}/edit")
    refute has_element?(form_live, "#api_spec_source")

    {:ok, _, _} =
      form_live
      |> form("#api_spec-form", api_spec: %{base_url: "http://elsewhere.test"})
      |> render_submit()
      |> follow_redirect(conn)

    assert Actuator.ApiSpecs.get_by_name("big").source == big
    assert Actuator.ApiSpecs.get_by_name("big").base_url == "http://elsewhere.test"
  end

  test "the show page offers a large source for download instead of inline", %{conn: conn} do
    big = large_json(400_000)
    spec = api_spec_fixture(%{name: "big", source: big})
    {:ok, view, _} = live(conn, ~p"/admin/api_specs/#{spec}")
    refute has_element?(view, "#source")
    assert has_element?(view, "#source-download")
    conn = get(conn, ~p"/admin/api_specs/#{spec}/source")
    assert response(conn, 200) == big
    assert get_resp_header(conn, "content-disposition") |> hd() =~ "big.json"
  end

  test "every upload shares the one configured limit", %{conn: conn} do
    mb = div(Application.fetch_env!(:actuator, :upload_limit), 1_000_000)
    assert mb >= 64

    for path <- [
          ~p"/admin/api_specs/new",
          ~p"/admin/yang_modules/new",
          ~p"/admin/transducers/new"
        ] do
      {:ok, _, html} = live(conn, path)
      assert html =~ "up to #{mb} MB", path
    end
  end

  test "the form says it is reading a file until the document is decoded", %{conn: conn} do
    {:ok, form_live, _} = live(conn, ~p"/admin/api_specs/new")

    # The render right after the upload shows the reading state; the task may finish any time after.
    html =
      form_live
      |> file_input("#api_spec-form", :file, [%{name: "big.yaml", content: large_yaml(600_000)}])
      |> render_upload("big.yaml")

    assert html =~ ~s(id="api_spec-reading") and html =~ "Reading big.yaml"
    assert html =~ ~r/<button[^>]*type="submit"[^>]*disabled/
    render_async(form_live, 10_000)
    refute has_element?(form_live, "#api_spec-reading")
    assert has_element?(form_live, "#api_spec-source-summary", "operations")
    refute has_element?(form_live, "#api_spec-form button[type=submit][disabled]")
  end
end
