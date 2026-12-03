defmodule ActuatorWeb.TransducerLive.Show do
  @moduledoc """
  Admin view of one transducer: live marking, journal events over PubSub, token
  injection, transition bindings, and the source.
  """
  use ActuatorWeb, :live_view

  alias Actuator.{ApiSpecs, Transducers}
  alias Actuator.Transducers.Instances

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} section={:transducers}>
      <div class="workflow-workspace">
        <.breadcrumb items={[
          %{label: "Transducers", navigate: ~p"/admin/transducers"},
          %{label: @transducer.name}
        ]} />
        <header class="workflow-heading">
          <h1>{@transducer.name}</h1>
          <div class="flex flex-wrap items-center gap-3">
            <span class="ds-tag">{if @transducer.enabled, do: "Enabled", else: "Disabled"}</span>
            <.button
              id="edit-workflow"
              navigate={~p"/admin/transducers/#{@transducer}/edit?return_to=show"}
            >
              Edit workflow
            </.button>
          </div>
        </header>

        <.key_value class="mb-6">
          <:item key="Listener">POST /t/{@transducer.name}</:item>
          <:item key="Entry place">{@transducer.entry_place}</:item>
          <:item key="Entry type">{entry_type(@net, @transducer.entry_place)}</:item>
        </.key_value>

        <section id="workflow-definition" aria-labelledby="workflow-definition-title">
          <div class="workflow-panel mb-4">
            <h2 id="workflow-definition-title">Workflow</h2>
            <div id="diagram" class="workflow-diagram">
              <.net
                id="net-diagram"
                net={@net}
                live={false}
                entry_place={@transducer.entry_place}
                bindings={
                  Map.new(@bindings, fn {t, b} -> {t, "#{b.api_spec.name}:#{b.operation_id}"} end)
                }
              />
            </div>
            <p class="workflow-muted">⇄ API binding</p>
            <details class="workflow-disclosure">
              <summary>View source</summary>
              <.code_block id="source" title="cpn-spec 1.0" code={@transducer.source} />
            </details>
          </div>

          <.card id="bindings" title="API bindings" density={:compact} flush class="mb-4">
            <p class="px-4 pb-2" style="color:var(--muted);font-size:var(--text-small);margin:0">
              A bound transition calls its API operation when it fires.
              <span :if={@transducer.enabled}>Changing a binding restarts the workflow and clears its tokens.</span>
            </p>
            <p :if={@operation_options == []} class="workflow-muted px-4 pb-2">
              <.link navigate={~p"/admin/api_specs/new"}>Add an API spec</.link>
              to choose an operation.
            </p>
            <div class="overflow-x-auto">
              <table class="ds-table ds-table--compact">
                <thead>
                  <tr>
                    <th scope="col" class="ds-table__th">Transition</th>
                    <th scope="col" class="ds-table__th">Operation</th>
                    <th scope="col" class="ds-table__th"><span class="sr-only">Actions</span></th>
                  </tr>
                </thead>
                <tbody>
                  <tr :for={t <- @transitions} id={"binding-#{t.name}"} class="ds-table__row">
                    <td class="ds-table__td">{t.name}</td>
                    <%= if binding = @bindings[t.name] do %>
                      <td class="ds-table__td">
                        <.link navigate={~p"/admin/api_specs/#{binding.api_spec}"}>
                          {binding.api_spec.name}:{binding.operation_id}
                        </.link>
                        <%= if operation = @bound_operations[t.name] do %>
                          <code class="workflow-muted block break-all">
                            {String.upcase(operation.method)} {binding.api_spec.base_url}{operation.path}
                          </code>
                        <% else %>
                          <span class="workflow-muted block">Operation missing from API spec</span>
                        <% end %>
                      </td>
                      <td class="ds-table__td" style="width:0">
                        <.link phx-click="unbind" phx-value-id={binding.id} class="ds-link">Unbind</.link>
                      </td>
                    <% else %>
                      <td class="ds-table__td" colspan="2">
                        <.form
                          :if={@operation_options != []}
                          for={@bind_form}
                          id={"bind-#{t.name}"}
                          phx-submit="bind"
                          class="flex items-center gap-2"
                        >
                          <.input type="hidden" name="transition" value={t.name} />
                          <.input
                            type="select"
                            name="operation"
                            value=""
                            id={"operation-#{t.name}"}
                            aria-label={"Operation for #{t.name}"}
                            prompt="Choose an operation"
                            options={@operation_options}
                            required
                          />
                          <.button type="submit" size={:sm} phx-disable-with="Binding…">Bind</.button>
                        </.form>
                        <span :if={@operation_options == []} class="workflow-muted">Unbound</span>
                      </td>
                    <% end %>
                  </tr>
                </tbody>
              </table>
            </div>
          </.card>
        </section>

        <section id="workflow-runtime" aria-labelledby="workflow-runtime-title">
          <h2 id="workflow-runtime-title" class="workflow-runtime-title">Execution</h2>
          <details :if={@status} class="workflow-disclosure mb-4">
            <summary>View live marking on the diagram</summary>
            <div class="workflow-diagram">
              <.net
                id="live-net-diagram"
                net={@net}
                marking={@status.marking}
                enabled={enabled_names(@net, @status.marking)}
                entry_place={@transducer.entry_place}
              />
            </div>
            <p class="workflow-muted mt-2">
              Circles show token counts. Filled bars are transitions that can fire.
            </p>
          </details>
          <div class="mb-4 grid gap-4 lg:grid-cols-2">
            <.card id="marking" title="Live marking" density={:compact} flush>
              <:actions><.state_tag state={@status && @status.state} /></:actions>
              <table :if={@status} class="ds-table ds-table--dense">
                <thead>
                  <tr>
                    <th scope="col" class="ds-table__th">Place</th>
                    <th scope="col" class="ds-table__th">Tokens</th>
                  </tr>
                </thead>
                <tbody>
                  <tr
                    :for={{place, tokens} <- Enum.sort(@status.marking)}
                    id={"place-#{place}"}
                    class="ds-table__row"
                  >
                    <td class="ds-table__td" style="white-space:nowrap">
                      {place}
                      <span class="ds-data" style="color:var(--accent)">{length(tokens)}</span>
                    </td>
                    <td class="ds-table__td" style="word-break:break-all">
                      <span :if={tokens == []} style="color:var(--muted)">—</span>
                      <div :for={token <- tokens}>{Jason.encode!(token)}</div>
                    </td>
                  </tr>
                </tbody>
              </table>
              <.state_panel :if={!@status} title="Not running.">
                {if @transducer.enabled,
                  do: "The instance is stopped.",
                  else: "Enable the listener to start the workflow."}
                <:action>
                  <.button navigate={~p"/admin/transducers/#{@transducer}/edit?return_to=show"}>Edit</.button>
                </:action>
              </.state_panel>
            </.card>

            <.card id="events" title="Events on this page" density={:compact} flush>
              <.log_view :if={@events != []} id="event-log" lines={@events} height="16rem" />
              <.state_panel :if={@events == []} title="No events yet.">
                Fired and failed transitions appear here as they happen.
              </.state_panel>
            </.card>
          </div>

          <details :if={@status} id="inject" class="workflow-disclosure mb-4">
            <summary>Send a live token</summary>
            <p id="inject-effect" class="workflow-muted">
              Places the JSON object on <code>{@transducer.entry_place}</code>
              in the running workflow.
              Bound transitions can call their APIs.
            </p>
            <.form
              for={@inject}
              id="inject-form"
              phx-submit="inject"
              class="flex flex-wrap items-end gap-2"
            >
              <div class="min-w-0 grow">
                <.input
                  field={@inject[:json]}
                  type="text"
                  label="Token (JSON object)"
                  spellcheck="false"
                  aria-describedby="inject-effect"
                />
              </div>
              <.button type="submit" phx-disable-with="Sending…">Send live token</.button>
            </.form>
          </details>
        </section>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    transducer = Transducers.get_transducer!(id)
    net = Transducers.Transducer.net(transducer)

    if connected?(socket),
      do: Phoenix.PubSub.subscribe(Actuator.PubSub, Instances.topic(transducer.name))

    {:ok,
     socket
     |> assign(:page_title, transducer.name)
     |> assign(:transducer, transducer)
     |> assign(:status, Instances.status(transducer.name))
     |> assign(:inject, to_form(%{"json" => ""}, as: :inject))
     |> assign(:net, net)
     |> assign(:transitions, net.transitions)
     |> assign(:bind_form, to_form(%{}))
     |> assign_bindings(transducer)
     |> assign(:events, [])}
  end

  defp entry_type(net, place) do
    Enum.find_value(net.places, "untyped", fn p -> p.name == place && p.type end)
  end

  defp enabled_names(net, marking) do
    for {transition, _} <- ExCpn.Marking.enabled(net, marking), do: transition.name
  end

  defp assign_bindings(socket, transducer) do
    bindings = Transducers.list_bindings(transducer)
    operations = ApiSpecs.all_operations()
    by_id = Map.new(operations, fn {spec, operation} -> {{spec.id, operation.id}, operation} end)

    assign(socket,
      bindings: Map.new(bindings, &{&1.transition, &1}),
      bound_operations:
        Map.new(bindings, &{&1.transition, by_id[{&1.api_spec_id, &1.operation_id}]}),
      operation_options:
        for {spec, op} <- operations do
          {"#{spec.name} · #{String.upcase(op.method)} #{op.path}", "#{spec.id}|#{op.id}"}
        end
    )
  end

  @impl true
  def handle_event("bind", %{"transition" => transition, "operation" => operation}, socket) do
    transducer = socket.assigns.transducer

    case String.split(operation, "|", parts: 2) do
      [spec_id, op_id] ->
        spec = ApiSpecs.get_api_spec!(spec_id)

        case Transducers.bind(transducer, transition, spec, op_id) do
          {:ok, _} ->
            {:noreply,
             socket
             |> assign_bindings(transducer)
             |> assign(:status, Instances.status(transducer.name))
             |> put_flash(:info, "Bound #{transition}.")}

          {:error, %Ecto.Changeset{} = cs} ->
            {:noreply, put_flash(socket, :error, "Could not bind: #{inspect(cs.errors)}")}
        end

      _ ->
        {:noreply, put_flash(socket, :error, "Choose an operation")}
    end
  end

  def handle_event("unbind", %{"id" => id}, socket) do
    transducer = socket.assigns.transducer
    binding = Enum.find(Map.values(socket.assigns.bindings), &(to_string(&1.id) == id))
    {:ok, _} = Transducers.unbind(binding)

    {:noreply,
     socket
     |> assign_bindings(transducer)
     |> assign(:status, Instances.status(transducer.name))
     |> put_flash(:info, "Unbound #{binding.transition}.")}
  end

  def handle_event("inject", %{"inject" => %{"json" => json}}, socket) do
    name = socket.assigns.transducer.name
    socket = assign(socket, :inject, to_form(%{"json" => json}, as: :inject))

    with {:ok, token} when is_map(token) <- Jason.decode(json),
         pid when is_pid(pid) <- Instances.lookup(name) do
      :ok = ExCpn.Instance.put_token(pid, socket.assigns.transducer.entry_place, token)

      {:noreply,
       socket
       |> assign(:status, Instances.status(name))
       |> put_flash(:info, "Token accepted at #{socket.assigns.transducer.entry_place}.")}
    else
      nil -> {:noreply, put_flash(socket, :error, "Transducer is not running")}
      _ -> {:noreply, put_flash(socket, :error, "Token must be a JSON object.")}
    end
  end

  @impl true
  def handle_info({:transducer, name, event}, socket) do
    {:noreply,
     socket
     |> assign(:status, Instances.status(name))
     |> update(:events, &Enum.take([describe(event) | &1], 50))}
  end

  # ponytail: events are kept in the LiveView, newest first, 50 deep; the
  # journal store replaces this when it exists.
  defp describe({:fired, t, binding, _marking}),
    do: line(:low, "fired #{t} #{Jason.encode!(binding)}")

  defp describe({:failed, t, reason, n}),
    do: line(:critical, "failed #{t} (#{n}) #{inspect(reason)}")

  defp line(severity, msg) do
    %{
      id: System.unique_integer([:positive]),
      ts: Time.utc_now() |> Time.truncate(:second) |> Time.to_string(),
      severity: severity,
      msg: msg
    }
  end
end
