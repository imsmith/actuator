defmodule ActuatorWeb.AuthorLiveReviewTest do
  use ActuatorWeb.ConnCase
  import Phoenix.LiveViewTest

  test "an edit carries a sequence number and the edited buffer's text is not echoed back (I6)",
       %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/author?demo=home")

    rule =
      view
      |> element("#buf-rule")
      |> render()
      |> LazyHTML.from_fragment()
      |> LazyHTML.attribute("data-text")
      |> hd()

    new = String.replace(rule, ~s(?light "on"]), ~s(?light "off"]), global: false)
    # the loop re-derives exactly the text that was sent: no text comes back, only marks and lints
    render_hook(view, "edit", %{"buffer" => "rule", "text" => new, "caret" => 0, "seq" => 7})
    assert_push_event(view, "buffer", %{buffer: "rule", seq: 7, text: nil, marks: [_ | _]})

    # the loop changes the text (the vocabulary names the thing `light`): the text comes back with the seq
    renamed = String.replace(new, ~s(?light "off"]), ~s(?lamp "off"]), global: false)
    render_hook(view, "edit", %{"buffer" => "rule", "text" => renamed, "caret" => 0, "seq" => 8})
    assert_push_event(view, "buffer", %{buffer: "rule", seq: 8, text: text})
    assert text =~ ~s(?light "off")
  end

  test "load refuses a name that is not a package name (I8)", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/author?load=../../etc")
    refute render(view) =~ "../../etc"
    assert has_element?(view, "#bus", "not a package name")
    view |> element("#save") |> render_click()

    refute File.exists?(
             Path.join([
               Application.get_env(:actuator, Actuator.Authoring)[:artifacts_path] || "",
               "..",
               "..",
               "etc",
               "author.tcl"
             ])
           )
  end

  test "accept with a failing projection puts the reasons on the bus (review)", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/author")
    view |> form("#accept-form", %{"accept" => %{"author" => "alice"}}) |> render_submit()
    assert has_element?(view, "#bus", "dry run")
  end
end
