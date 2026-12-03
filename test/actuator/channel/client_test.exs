defmodule Actuator.Channel.ClientTest do
  use Actuator.DataCase, async: false

  import Actuator.TransducersFixtures
  alias Actuator.{Channel, Principals, Versions}
  alias Actuator.Channel.Client

  setup do
    previous = Application.get_env(:actuator, Channel, [])
    on_exit(fn -> Application.put_env(:actuator, Channel, previous) end)
    Req.Test.set_req_test_to_shared(%{})
    on_exit(fn -> Req.Test.set_req_test_to_private(%{}) end)
    {:ok, _} = Principals.create("bob", ["approve"])
    %{previous: previous}
  end

  defp approved do
    t = transducer_fixture()

    {:ok, v} =
      Versions.create_draft(t, verified(%{source: other_source(), entry_place: "inbox"}), "alice")

    {:ok, v} = Versions.approve(v, "bob")
    v
  end

  test "explicit config wins over the file, and https is required unless insecure", %{
    previous: prev
  } do
    :ok = Actuator.Secrets.put("remote", "cred-1")

    Application.put_env(
      :actuator,
      Channel,
      Keyword.merge(prev,
        url: "http://x",
        credential_secret: "remote",
        file: "/nonexistent",
        insecure: false
      )
    )

    assert {:error, "channel url must be https: http://x"} = Client.config()

    Application.put_env(
      :actuator,
      Channel,
      Keyword.merge(prev,
        url: "https://x",
        credential_secret: "remote",
        file: "/nonexistent",
        insecure: false
      )
    )

    assert {:ok, %{url: "https://x", credential: "cred-1", source: :config}} = Client.config()
  end

  test "a missing channel file is reported with its path", %{previous: prev} do
    Application.put_env(
      :actuator,
      Channel,
      Keyword.merge(prev, file: "/nonexistent/channel", insecure: true) |> Keyword.drop([:url])
    )

    assert {:error, msg} = Client.config()
    assert msg =~ "/nonexistent/channel"
  end

  test "the channel file is read when there is no explicit config", %{previous: prev} do
    path = Path.join(System.tmp_dir!(), "actuator-client-#{System.unique_integer([:positive])}")
    File.write!(path, "http://127.0.0.1:1 cred-file\n")
    on_exit(fn -> File.rm(path) end)

    Application.put_env(
      :actuator,
      Channel,
      Keyword.merge(prev, file: path, insecure: true) |> Keyword.drop([:url])
    )

    assert {:ok, %{url: "http://127.0.0.1:1", credential: "cred-file", source: :file}} =
             Client.config()

    # Stale: nothing listens there. Reported, not raised.
    Req.Test.stub(Client, fn conn -> Req.Test.transport_error(conn, :econnrefused) end)
    assert {:error, msg} = Client.journal(0)
    assert msg =~ "127.0.0.1:1"
  end

  test "deploy posts the bundle with the bearer credential and marks the version deployed" do
    Req.Test.stub(Client, fn conn ->
      assert ["Bearer " <> _] = Plug.Conn.get_req_header(conn, "authorization")
      assert conn.request_path == "/channel/deploy"

      assert %{
               "bundle" => %{"manifest.tcl" => _, "action-model.cpn.tcl" => _},
               "approved_by" => "bob"
             } = conn.body_params

      conn
      |> Plug.Conn.put_status(201)
      |> Req.Test.json(%{"version" => 1, "unresolved_secrets" => []})
    end)

    v = approved()
    assert {:ok, %{"version" => 1}} = Client.deploy(v, "bob")
    assert %{status: "deployed", deployed_at: %DateTime{}} = Versions.get!(v.id)
    t = Actuator.Transducers.get_transducer!(v.transducer_id)
    refute t.current_version_id == v.id
  end

  test "a refusal is reported and the version stays approved" do
    Req.Test.stub(Client, fn conn ->
      conn
      |> Plug.Conn.put_status(422)
      |> Req.Test.json(%{
        "error" => "bundle refused",
        "bindings" => ["set: operation_id is not in the spec"]
      })
    end)

    v = approved()
    assert {:error, msg} = Client.deploy(v, "bob")
    assert msg =~ "422" and msg =~ "bundle refused"
    assert Versions.get!(v.id).status == "approved"
  end

  test "journal and versions are fetched with the credential" do
    Req.Test.stub(Client, fn conn ->
      case conn.request_path do
        "/channel/journal" ->
          conn
          |> Plug.Conn.put_resp_header("x-actuator-cursor", "7")
          |> Req.Test.json([
            %{
              "specversion" => "1.0",
              "type" => "org.actuator.run.accepted",
              "subject" => "jobs/3"
            }
          ])

        "/channel/versions" ->
          Req.Test.json(conn, [%{"transducer" => "lights", "number" => 1, "status" => "deployed"}])
      end
    end)

    assert {:ok, [%{"subject" => "jobs/3"}], 7} = Client.journal(0)
    assert {:ok, [%{"transducer" => "lights"}]} = Client.versions()
  end

  test "the sent manifest keeps the stored catalog line, and a changed spec refuses to deploy" do
    test = self()

    Req.Test.stub(Client, fn conn ->
      send(test, {:manifest, conn.body_params["bundle"]["manifest.tcl"]})
      conn |> Plug.Conn.put_status(201) |> Req.Test.json(%{"version" => 1})
    end)

    v = approved()

    {:ok, v} =
      v
      |> Ecto.Changeset.change(
        manifest:
          String.replace(
            Actuator.Artifacts.bundle(v)["manifest.tcl"],
            "catalog - -",
            "catalog /somewhere abc123"
          )
      )
      |> Actuator.Repo.update()

    assert {:ok, _} = Client.deploy(v, "bob")
    assert_received {:manifest, sent}
    assert sent =~ "catalog /somewhere abc123"

    v2 = approved()

    {:ok, v2} =
      v2
      |> Ecto.Changeset.change(
        manifest: Actuator.Artifacts.bundle(v2)["manifest.tcl"] <> "spec ghost 0000\n"
      )
      |> Actuator.Repo.update()

    assert {:error, msg} = Client.deploy(v2, "bob")
    assert msg =~ "differs" or msg =~ "manifest"
  end

  test "only an approved version is sent" do
    t = transducer_fixture()

    {:ok, draft} =
      Versions.create_draft(t, verified(%{source: other_source(), entry_place: "inbox"}), "alice")

    assert {:error, "version is draft"} = Client.deploy(draft, "bob")
  end
end
