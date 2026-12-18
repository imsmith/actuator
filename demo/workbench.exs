alias Actuator.{Callers, Channel, Transducers, Versions}
role = Actuator.role()
endpoint = ActuatorWeb.Endpoint
config = Application.fetch_env!(:actuator, endpoint)

Application.put_env(
  :actuator,
  endpoint,
  Keyword.merge(config,
    server: true,
    watchers: [],
    code_reloader: false,
    live_reload: nil
  )
)

Application.put_env(:actuator, :workers, 1)
runtime = :actuator_runtime@localhost

if role == :authoring do
  true = Node.connect(runtime)
  Application.put_env(:actuator, :runtime_node, runtime)
end

{:ok, _} = Application.ensure_all_started(:actuator)

if role == :runtime do
  File.write!(System.fetch_env!("RUNTIME_READY"), endpoint.public_url())
else
  {:ok, _} = Channel.Client.versions()
  runtime_url = :erpc.call(runtime, endpoint, :public_url, [])
  Application.put_env(:actuator, :peer_admin_url, runtime_url)

  :ok =
    :erpc.call(runtime, Application, :put_env, [:actuator, :peer_admin_url, endpoint.public_url()])

  with %{current_version_id: id} = t when is_integer(id) <-
         :erpc.call(runtime, Transducers, :get_by_name, ["quarantine-pair"]),
       %{label: label} <- :erpc.call(runtime, Versions, :get!, [id]),
       %{base_url: "http://127.0.0.1:4188"} <-
         :erpc.call(runtime, Actuator.ApiSpecs, :get_by_name, ["warehouse-bins"]),
       %{} = local <- Transducers.get_by_name("quarantine-pair"),
       %{status: "deployed"} = v <- Enum.find(Versions.list(local), &(&1.label == label)) do
    {:ok, token, _} = :erpc.call(runtime, Callers, :issue, [t, "local-workbench"])

    Application.put_env(:actuator, :warehouse_demo, %{
      runtime_url: runtime_url,
      token: token,
      reset: System.fetch_env!("WAREHOUSE_RESET_TOKEN"),
      version: v.id,
      endpoint: t.name
    })

    Code.require_file("demo/warehouse_client.exs")
    Application.put_env(:actuator, :warehouse_caller, &WarehouseClient.run/1)
  else
    _ -> :ok
  end

  IO.puts("Workbench ready #{endpoint.public_url()}/admin/authoring")
end

Process.sleep(:infinity)
