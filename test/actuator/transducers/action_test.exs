defmodule Actuator.Transducers.ActionTest do
  # Req.Test stubs are shared with the instance's task process, so not async.
  use Actuator.DataCase, async: false

  import Actuator.ApiSpecsFixtures
  import Actuator.TransducersFixtures
  alias Actuator.ApiSpecs.ApiSpec
  alias Actuator.{Jobs, Transducers}
  alias Actuator.Transducers.Action

  setup do
    Req.Test.set_req_test_to_shared(%{})
    on_exit(fn -> Req.Test.set_req_test_to_private(%{}) end)
    :ok
  end

  test "PUT fills path params, sends the rest as JSON, carries the secret as Authorization, produces the response" do
    spec = api_spec_fixture(%{secret_name: "fw", secret_value: "Bearer s3cret"})
    op = ApiSpec.operation(spec, "setState")
    test = self()

    Req.Test.stub(Action, fn conn ->
      send(
        test,
        {:request, conn.method, conn.request_path,
         Plug.Conn.get_req_header(conn, "authorization"), conn.body_params}
      )

      Req.Test.json(conn, %{"ok" => true})
    end)

    assert {:ok, produced} =
             Action.perform(spec, op, %{"id" => "lamp-1", "state" => "on"}, ["done"])

    assert_received {:request, "PUT", "/api/devices/lamp-1/state", ["Bearer s3cret"],
                     %{"state" => "on"}}

    assert produced == %{
             "done" => %{
               "id" => "lamp-1",
               "state" => "on",
               "status" => 200,
               "response" => %{"ok" => true}
             }
           }
  end

  test "GET sends the token as query params; non-2xx is an error" do
    spec = api_spec_fixture()
    op = ApiSpec.operation(spec, "listDevices")
    test = self()

    Req.Test.stub(Action, fn conn ->
      send(test, {:query, conn.query_string})
      conn |> Plug.Conn.put_status(503) |> Req.Test.json(%{"error" => "down"})
    end)

    assert {:error, {:http, 503, %{"error" => "down"}}} =
             Action.perform(spec, op, %{"room" => "den"}, [])

    assert_received {:query, "room=den"}
  end

  test "a bound transition calls the API when it fires and the response lands downstream" do
    spec = api_spec_fixture()
    t = transducer_fixture()

    Req.Test.stub(Action, fn conn -> Req.Test.json(conn, %{"applied" => true}) end)
    assert {:ok, _} = Transducers.bind(t, "handle", spec, "setState")

    job = Jobs.enqueue(t, %{"id" => "lamp-9"})
    :ok = Jobs.work()
    marking = Jobs.get(t.name, job.id).result["marking"]

    assert [%{"id" => "lamp-9", "status" => 200, "response" => %{"applied" => true}}] =
             marking["done"]
  end

  test "binding validates transition and operation; unbind removes the action" do
    spec = api_spec_fixture()
    t = transducer_fixture()

    assert {:error, cs} = Transducers.bind(t, "nope", spec, "setState")
    assert %{transition: ["is not in the net"]} = errors_on(cs)
    assert {:error, cs} = Transducers.bind(t, "handle", spec, "nope")
    assert %{operation_id: ["is not in the spec"]} = errors_on(cs)

    {:ok, binding} = Transducers.bind(t, "handle", spec, "setState")
    assert {:error, cs} = Transducers.bind(t, "handle", spec, "listDevices")
    assert %{transducer_id: ["is already bound"]} = errors_on(cs)

    assert [%{transition: "handle", api_spec: %{id: _}}] = Transducers.list_bindings(t)
    {:ok, _} = Transducers.unbind(binding)
    assert Transducers.list_bindings(t) == []
    assert Transducers.actions(t, Transducers.Transducer.net(t)) == %{}
  end

  test "a binding with slots renders the request through its template" do
    spec = api_spec_fixture(%{source: Actuator.ApiSpecsFixtures.lamp_json()})
    op = ApiSpec.operation(spec, "setState")
    test = self()

    Req.Test.stub(Action, fn conn ->
      send(test, {:request, conn.method, conn.request_path, conn.body_params})
      Req.Test.json(conn, %{"ok" => true})
    end)

    slots = %{"id" => "device", "state" => "state"}

    assert {:ok, _} =
             Action.perform(spec, op, %{"device" => "lamp-2", "state" => "on"}, ["done"], slots)

    assert_received {:request, "PUT", "/devices/lamp-2/state", %{"state" => "on"}}
  end

  test "a binding with slots that the token cannot fill is an error, nothing sent" do
    spec = api_spec_fixture(%{source: Actuator.ApiSpecsFixtures.lamp_json()})
    op = ApiSpec.operation(spec, "setState")
    Req.Test.stub(Action, fn conn -> Req.Test.json(conn, %{}) end)

    assert {:error, {:unfilled, ["state"]}} =
             Action.perform(spec, op, %{"device" => "lamp-2"}, ["done"], %{
               "id" => "device",
               "state" => "state"
             })
  end

  test "a secret that cannot be resolved fails before anything is sent" do
    spec = api_spec_fixture(%{secret_name: "ghost"})
    op = ApiSpec.operation(spec, "setState")
    test = self()

    Req.Test.stub(Action, fn conn ->
      send(test, :sent)
      Req.Test.json(conn, %{})
    end)

    assert {:error, {:secret, "ghost", :not_found}} =
             Action.perform(spec, op, %{"id" => "lamp-1"}, [])

    refute_received :sent
  end
end
