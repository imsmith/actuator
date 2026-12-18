defmodule ActuatorWeb.ChannelControllerTest do
  use ActuatorWeb.ConnCase, async: false

  alias Actuator.{ApiSpecs, Artifacts, Channel, Journal, Principals, Repo, Transducers, Versions}
  alias Actuator.Authoring.{Catalog, Session}
  alias Actuator.Transducers.Transducer

  @fixtures Path.expand("../../support/fixtures/catalog", __DIR__)
  @lights "# Lights\n\n```trigger\ndevice: device-id\nstate: lamp-state\n```\n\n```action set\nfire lamp setState\nsnapshot getDevice\neffect tighten\nid: $device\nstate: $state\n```\n\n```scenarios\nevery-action-fires\n```\n"

  defp authed(conn), do: put_req_header(conn, "authorization", "Bearer " <> Channel.credential())

  # A bundle for "lights" whose spec names the secret "fw", then a clean database as another host would have.
  defp bundle_from_elsewhere do
    catalog = Catalog.load(@fixtures)

    {:ok, v} =
      Session.accept(Session.evaluate(@lights, catalog), "lights", catalog, author: "alice")

    spec = ApiSpecs.get_by_name("lamp")
    {:ok, _} = ApiSpecs.update_api_spec(spec, %{secret_name: "fw", secret_value: "Bearer x"})
    bundle = Artifacts.bundle(v, catalog: catalog)
    Repo.delete_all(Transducer)
    Repo.delete_all(ApiSpecs.ApiSpec)
    Repo.delete_all(Actuator.Secrets.Secret)
    bundle
  end

  setup do
    {:ok, _} = Principals.create("bob", ["approve"])
    :ok
  end

  test "no or wrong credential is 401 without detail", %{conn: conn} do
    assert json_response(post(conn, ~p"/channel/deploy", %{}), 401) == %{
             "error" => "unauthorized"
           }

    conn = put_req_header(conn, "authorization", "Bearer nope")
    assert json_response(get(conn, ~p"/channel/versions"), 401) == %{"error" => "unauthorized"}
  end

  test "a deploy creates, approves and deploys the version; missing secrets are warned", %{
    conn: conn
  } do
    bundle = bundle_from_elsewhere()

    conn =
      authed(conn) |> post(~p"/channel/deploy", %{"bundle" => bundle, "approved_by" => "bob"})

    assert %{
             "transducer" => "lights",
             "version" => 1,
             "previous" => nil,
             "unresolved_secrets" => ["fw"]
           } = json_response(conn, 201)

    t = Transducers.get_by_name("lights")
    assert %{status: "deployed", approved_by: "bob", author: "alice"} = Versions.current(t)
    assert Transducers.get_enabled("lights")
    assert [_] = Transducers.list_bindings(Versions.current(t))
  end

  test "an approver unknown here, or without approve, is 409", %{conn: conn} do
    bundle = bundle_from_elsewhere()
    {:ok, _} = Principals.create("carol", ["author"])

    for by <- ["nobody", "carol"] do
      conn =
        authed(conn)
        |> post(~p"/channel/deploy", %{"bundle" => bundle, "approved_by" => by})

      assert json_response(conn, 409)["error"] =~ by
    end

    assert Transducers.list_transducers() == []
  end

  test "an unknown operation in a binding is refused and nothing is written", %{conn: conn} do
    bundle = bundle_from_elsewhere()

    bundle =
      Map.put(
        bundle,
        "bindings.tcl",
        "set lamp noSuchOp tighten getDevice 10000 {id device state state}\n"
      )

    conn =
      authed(conn) |> post(~p"/channel/deploy", %{"bundle" => bundle, "approved_by" => "bob"})

    assert %{"bindings" => [msg]} = json_response(conn, 422)
    assert msg =~ "set" and msg =~ "operation"
    assert Transducers.list_transducers() == [] and ApiSpecs.list_api_specs() == []
  end

  test "a bundle without an action model is 422", %{conn: conn} do
    conn =
      authed(conn)
      |> post(~p"/channel/deploy", %{
        "bundle" => %{"manifest.tcl" => "transducer x\n"},
        "approved_by" => "bob"
      })

    assert json_response(conn, 422)["error"] =~ "action-model.cpn.tcl"
  end

  test "journal pull pages by id and sets the cursor", %{conn: conn} do
    for i <- 1..3, do: Journal.record!(%{topic: "t.#{i}"})
    conn = authed(conn) |> get(~p"/channel/journal?after=0&limit=2")
    assert [%{"specversion" => "1.0"}, _] = json_response(conn, 200)
    [cursor] = get_resp_header(conn, "x-actuator-cursor")
    conn = authed(build_conn()) |> get(~p"/channel/journal?after=#{cursor}")
    assert [_] = json_response(conn, 200)
  end

  test "versions are listed newest first", %{conn: conn} do
    _ = bundle_from_elsewhere()
    t = Actuator.TransducersFixtures.transducer_fixture()
    conn = authed(conn) |> get(~p"/channel/versions")

    assert [%{"transducer" => name, "number" => 1, "status" => "deployed"}] =
             json_response(conn, 200)

    assert name == t.name
  end

  test "the same bundle twice is one version, numbered as the manifest says", %{conn: conn} do
    # A renumbered manifest no longer matches its lineage, so this is a bundle without one.
    bundle =
      bundle_from_elsewhere()
      |> Map.update!("manifest.tcl", &String.replace(&1, "version 1", "version 7"))
      |> Map.delete("lineage.json")

    c1 = authed(conn) |> post(~p"/channel/deploy", %{"bundle" => bundle, "approved_by" => "bob"})
    assert %{"version" => 7} = json_response(c1, 201)
    c2 = authed(conn) |> post(~p"/channel/deploy", %{"bundle" => bundle, "approved_by" => "bob"})
    assert %{"version" => 7, "status" => "deployed"} = json_response(c2, 200)
    assert [_] = Versions.list(Transducers.get_by_name("lights"))
  end

  test "malformed bundles are 422, never 500", %{conn: conn} do
    good = bundle_from_elsewhere()

    bad = [
      Map.put(good, "bindings.tcl", "set lamp setState tighten getDevice soon {}\n"),
      Map.put(good, "bindings.tcl", 5),
      Map.put(good, "specs/lamp.json", "{not json"),
      Map.put(
        good,
        "manifest.tcl",
        String.replace(good["manifest.tcl"], "transducer lights\n", "")
      )
    ]

    for bundle <- bad do
      conn =
        authed(conn) |> post(~p"/channel/deploy", %{"bundle" => bundle, "approved_by" => "bob"})

      assert %{"error" => _} = json_response(conn, 422)
    end

    assert Transducers.list_transducers() == []
  end

  test "the authenticated event feed preserves the native envelope and filters by policy", %{
    conn: conn
  } do
    entry = Journal.record!(%{topic: "action.request", transducer: "hall"})
    Journal.record!(%{topic: "action.response", transducer: "other"})
    assert json_response(get(conn, ~p"/channel/events/stream?transducer=hall"), 401)
    assert json_response(get(authed(conn), ~p"/channel/events/stream"), 400)
    assert json_response(get(conn, ~p"/channel/events?transducer=hall"), 401)
    [event] = authed(conn) |> get(~p"/channel/events?transducer=hall") |> json_response(200)
    assert event["id"] == entry.event["id"]
    assert event["topic"] == "action.request"
    assert event["metadata"]["transducer"] == "hall"
    refute Map.has_key?(event, "specversion")
  end
end
