defmodule ActuatorWeb.DeploymentsLiveTest do
  use ActuatorWeb.ConnCase
  import Phoenix.LiveViewTest

  import Actuator.TransducersFixtures
  alias Actuator.{Principals, Versions}
  alias Actuator.Channel.Client

  setup do
    Req.Test.set_req_test_to_shared(%{})
    on_exit(fn -> Req.Test.set_req_test_to_private(%{}) end)

    Req.Test.stub(Client, fn conn ->
      case conn.request_path do
        "/channel/journal" ->
          conn |> Plug.Conn.put_resp_header("x-actuator-cursor", "0") |> Req.Test.json([])

        "/channel/versions" ->
          Req.Test.json(conn, [])

        "/channel/deploy" ->
          conn |> Plug.Conn.put_status(201) |> Req.Test.json(%{"version" => 2})
      end
    end)

    {:ok, _} = Principals.create("bob", ["approve"])
    t = transducer_fixture()

    {:ok, v} =
      Versions.create_draft(t, verified(%{source: other_source(), entry_place: "inbox"}), "alice")

    %{version: v}
  end

  test "approve as a principal, then deploy over the channel", %{conn: conn, version: v} do
    {:ok, view, _} = live(conn, ~p"/admin/deployments")
    assert has_element?(view, "#channel")
    assert has_element?(view, "#version-#{v.id}", "draft")

    view |> element("#principal-form") |> render_change(%{"principal" => %{"name" => "bob"}})
    view |> element("#approve-#{v.id}") |> render_click()
    assert has_element?(view, "#version-#{v.id}", "approved")

    view |> element("#deploy-#{v.id}") |> render_click()
    assert has_element?(view, "#version-#{v.id}", "deployed")
    assert Versions.get!(v.id).status == "deployed"
  end

  test "an author approving their own version is told so", %{conn: conn, version: v} do
    {:ok, _} = Principals.create("alice", ["author", "approve"])
    {:ok, view, _} = live(conn, ~p"/admin/deployments")
    view |> element("#principal-form") |> render_change(%{"principal" => %{"name" => "alice"}})
    view |> element("#approve-#{v.id}") |> render_click()
    assert has_element?(view, "#version-#{v.id}", "draft")
    assert render(view) =~ "own version"
  end
end
