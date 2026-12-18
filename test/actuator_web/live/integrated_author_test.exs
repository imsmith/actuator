defmodule ActuatorWeb.IntegratedAuthorTest do
  use ActuatorWeb.ConnCase
  import Phoenix.LiveViewTest
  alias Actuator.{Artifacts, Transducers, Versions}

  test "changing a proposition changes the rule, survives deployment and opens as a new revision",
       %{conn: conn} do
    {:ok, _} = Actuator.Principals.create("alice", ["author"])
    {:ok, v, _} = live(conn, ~p"/admin/authoring?demo=home")
    v |> form("#repl-form", console: %{line: "run"}) |> render_submit()
    assert has_element?(v, "#repl-history", "PUT /lights/")
    v |> element("#view-records") |> render_click()
    v |> element("#proposition-1 [phx-value-mode=forbidden]") |> render_click()
    assert has_element?(v, "#proposition-1 [phx-value-mode=forbidden][aria-pressed=true]")
    assert_push_event(v, "buffer", %{buffer: "rule", text: rule})
    assert rule =~ "¬P urn:actuator:home#1"
    v |> form("#authoring-accept-form", accept: %{author: "alice"}) |> render_submit()
    assert_redirect(v, ~p"/admin/deployments")
    t = Transducers.get_by_name("home")
    [draft] = Versions.list(t)
    bundle = Artifacts.bundle(draft)
    assert {:ok, [%{modality: :forbidden} | _]} = ExCommonrule.parse_all(bundle["policies.cr"])
    assert {:ok, _} = Anemos.Parser.parse(bundle["rule.anemos"])
    assert bundle["author.tcl"] =~ "modality=forbidden"
    {:ok, _} = Actuator.Principals.create("bob", ["approve"])
    {:ok, approved} = Versions.approve(draft, "bob")
    {:ok, _} = Versions.deploy(approved)
    {:ok, reopened, _} = live(conn, ~p"/admin/authoring?version=#{draft.id}")
    assert has_element?(reopened, "#version-origin", "deployed v1")
    assert has_element?(reopened, "#proposition-1 [phx-value-mode=forbidden][aria-pressed=true]")
    reopened |> element("#view-records") |> render_click()
    reopened |> element("#proposition-1 [phx-value-mode=obligatory]") |> render_click()
    reopened |> form("#authoring-accept-form", accept: %{author: "alice"}) |> render_submit()
    assert_redirect(reopened, ~p"/admin/deployments")
    second = Enum.find(Versions.list(t), &(&1.number == 2))
    assert second.status == "draft"
    assert {:ok, [%{modality: :obligatory} | _]} = ExCommonrule.parse_all(second.policies)
    assert Versions.get!(draft.id).status == "deployed"
  end

  test "Anemos edits rederive the action model and invalid input blocks saving", %{conn: conn} do
    {:ok, v, _} = live(conn, ~p"/admin/authoring?demo=home")
    v |> element("#view-rule") |> render_click()

    rule =
      v
      |> element("#buf-rule")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.attribute("data-text")
      |> hd()

    new = String.replace(rule, ~s(?light "on"]), ~s(?light "off"]), global: false)
    render_hook(v, "edit", %{"buffer" => "rule", "text" => new})
    assert_push_event(v, "buffer", %{buffer: "cpn", text: cpn})
    assert cpn =~ ~s(state {"off"})
    render_hook(v, "edit", %{"buffer" => "rule", "text" => "rule {"})
    assert has_element?(v, "#authoring-accept[disabled]")
  end

  test "Markdown chains expose parser-checked records and commands", %{conn: conn} do
    {:ok, v, _} = live(conn, ~p"/admin/authoring")
    assert has_element?(v, "#anemos-editor", "LAMP::setState")
    v |> form("#authoring-accept-form", accept: %{name: "hall"}) |> render_submit()
    [draft] = Versions.list(Transducers.get_by_name("hall"))
    assert {:ok, [%{modality: :known}]} = ExCommonrule.parse_all(draft.policies)
    assert {:ok, _} = Anemos.Parser.parse(draft.rule)
    assert draft.rule =~ "CMD_HALL"
    assert draft.workbench_source
  end
end
