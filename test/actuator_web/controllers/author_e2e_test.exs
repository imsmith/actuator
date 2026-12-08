defmodule ActuatorWeb.AuthorE2ETest do
  @moduledoc "The Home demo end to end: record → loop → accept → bundle → load → approve → deploy → POST /t/home."
  use ActuatorWeb.ConnCase, async: false

  import Actuator.TransducersFixtures, only: [caller_token: 2]

  alias Actuator.{Artifacts, Jobs, Principals, Transducers, Versions}
  alias Actuator.Authoring.{Catalog, Loop, Record, Session}

  test "home: accept from the loop, bundle, load, deploy, and the listener answers", %{conn: conn} do
    {:ok, rec, []} = Record.decode(File.read!("priv/authoring/demo/home.tcl"))
    catalog = Catalog.load(Catalog.default_path())
    loop = Loop.new(rec, catalog)
    assert loop.projection.diagnostics == [] and loop.projection.dry_run.passed?

    assert {:ok, v} =
             Session.accept(loop.projection, "home", catalog,
               author: "alice",
               extra: Loop.extra(loop)
             )

    b = Artifacts.bundle(v)

    for f <-
          ~w(author.tcl policies.cr rule.anemos action-model.cpn.tcl bindings.tcl data-model/home.yang specs/home.json),
        do: assert(Map.has_key?(b, f), f)

    assert {:ok, %{diagnostics: []}} = Artifacts.load(b)
    assert {:ok, _} = ExCommonrule.parse_all(b["policies.cr"])
    assert {:ok, _} = Anemos.Parser.parse(b["rule.anemos"])

    {:ok, _} = Principals.create("bob", ["approve"])
    {:ok, v} = Versions.approve(v, "bob")
    {:ok, _} = Versions.deploy(v)
    t = Transducers.get_enabled("home")
    assert t

    conn =
      conn
      |> authed(caller_token(t, "sentinel"))
      |> post(~p"/t/home", %{"sensor" => "hall", "presence" => true, "light" => "lamp-1"})

    assert %{"status" => "queued"} = json_response(conn, 202)
    assert [_ | _] = Jobs.recent(t)
  end
end
