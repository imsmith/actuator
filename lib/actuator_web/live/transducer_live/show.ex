defmodule ActuatorWeb.TransducerLive.Show do
  @moduledoc """
  Admin view of one transducer: its jobs (live over PubSub), a form to queue
  one, transition bindings, and the source.
  """
  use ActuatorWeb, :live_view

  alias Actuator.{ApiSpecs, Jobs, Transducers}

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} section={:transducers}>
      <.breadcrumb items={[
        %{label: "Transducers", navigate: ~p"/admin/transducers"},
        %{label: @transducer.name}
      ]} />
      <.header>
        {@transducer.name}
        <:actions>
          <.button :if={@workbench_url} id="edit-policy" icon="m-edit" href={@workbench_url}>
            Edit in workbench
          </.button>
          <.button
            id="edit-workflow"
            icon="m-edit"
            navigate={~p"/admin/transducers/#{@transducer}/edit?return_to=show"}
          >
            Edit transducer
          </.button>
        </:actions>
      </.header>

      <.key_value class="mb-6">
        <:item key="Listener">POST /t/{@transducer.name} → {@transducer.entry_place}</:item>
        <:item key="Entry type">{entry_type(@net, @transducer.entry_place)}</:item>
        <:item key="Policy label">
          <code :if={@version} id="policy-label" class="ds-data select-all">{@version.label}</code>
          <span :if={is_nil(@version)} style="color:var(--muted)">no version yet</span>
        </:item>
        <:item key="Bindings">
          <span :if={@bindings == %{}} style="color:var(--muted)">none</span>
          <span :for={{t, b} <- @bindings} class="mr-4">
            {t} → {b.api_spec.name}:{b.operation_id} · {b.effect}<span :if={b.snapshot_operation_id}>, snapshot {b.snapshot_operation_id}</span>
          </span>
        </:item>
      </.key_value>

      <div
        id="mttc"
        class="grid gap-3 mb-4"
        style="grid-template-columns: repeat(auto-fit, minmax(10rem, 1fr))"
      >
        <.stat_tile id="mttc-tile" label="MTTC" value={@mttc.mttc_s || "—"} unit={@mttc.mttc_s && "s"}>
          <span :if={@mttc.reason} class="ds-label">{@mttc.reason}</span>
        </.stat_tile>
        <.stat_tile label="p95" value={@mttc.p95_s || "—"} unit={@mttc.p95_s && "s"} />
        <.stat_tile label="Confirmed" value={@mttc.confirmed} />
        <.stat_tile label="Unconfirmed" value={@mttc.unconfirmed_contained} />
      </div>

      <.card id="diagram" title="Net" density={:compact} class="mb-4">
        <.net
          id="net-diagram"
          net={@net}
          bindings={Map.new(@bindings, fn {t, b} -> {t, "#{b.api_spec.name}:#{b.operation_id}"} end)}
        />
        <p class="ds-label mt-2">⇄ bound to an operation</p>
      </.card>

      <.card id="jobs" title="Jobs" density={:compact} flush class="mb-4">
        <:actions>
          <.state_tag state={if @transducer.enabled, do: :enabled, else: :disabled} />
        </:actions>
        <table :if={@jobs != []} class="ds-table ds-table--dense">
          <thead>
            <tr>
              <th scope="col" class="ds-table__th">Job</th>
              <th scope="col" class="ds-table__th">Status</th>
              <th scope="col" class="ds-table__th">Code</th>
              <th scope="col" class="ds-table__th">Token</th>
              <th scope="col" class="ds-table__th">Result</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={job <- @jobs} id={"job-#{job.id}"} class="ds-table__row">
              <td class="ds-table__td ds-data">
                <.link navigate={~p"/admin/runs/#{job.id}"} id={"job-#{job.id}-run"}>{job.id}</.link>
                <a
                  id={"job-#{job.id}-journal"}
                  href={~p"/t/#{@transducer.name}/jobs/#{job.id}/journal"}
                  class="ds-label ml-2"
                >journal</a>
              </td>
              <td class="ds-table__td"><.state_tag state={job.status} /></td>
              <td class="ds-table__td ds-data">{job.code}</td>
              <td class="ds-table__td" style="word-break:break-all">{Jason.encode!(job.token)}</td>
              <td class="ds-table__td" style="word-break:break-all">
                <span :if={is_nil(job.result)} style="color:var(--muted)">—</span>
                <span :if={job.result}>{Jason.encode!(job.result)}</span>
              </td>
            </tr>
          </tbody>
        </table>
        <.state_panel :if={@jobs == []} title="No jobs yet.">
          Every POST to the listener appears here as it is queued, run, and finished.
        </.state_panel>
      </.card>

      <.card :if={@transducer.enabled} id="inject" title="Queue a job" density={:compact} class="mb-4">
        <.form for={@inject} id="inject-form" phx-submit="inject" class="flex items-end gap-2">
          <div class="grow">
            <.input field={@inject[:json]} type="text" placeholder={~s({"device": "lamp-1"})} />
          </div>
          <.button type="submit" variant={:primary} icon="m-send">Queue on {@transducer.entry_place}</.button>
        </.form>
      </.card>

      <.card id="callers-card" title="Callers" density={:compact} class="mb-4">
        <p style="color:var(--muted);font-size:var(--text-small);margin:0 0 .5rem">
          A credential per caller. The token is shown once, here, and stored only as a hash.
        </p>
        <p :if={@token} id="caller-token-line" class="ds-label">
          Token for {@token.name} (copy it now):
          <code id="caller-token" class="ds-data">{@token.value}</code>
        </p>
        <.form
          for={@caller_form}
          id="caller-form"
          phx-submit="issue"
          class="flex items-end gap-2 mb-3"
        >
          <div class="grow">
            <.input
              field={@caller_form[:name]}
              type="text"
              label="Caller name"
              placeholder="sentinel"
            />
          </div>
          <.button type="submit" variant={:primary} icon="m-add">Issue credential</.button>
        </.form>
        <ul id="callers">
          <li :for={c <- @callers} id={"caller-#{c.id}"} class="flex items-center gap-2">
            <span class="ds-data">{c.name}</span>
            <span :if={c.revoked_at} style="color:var(--muted)">revoked</span>
            <.button
              :if={is_nil(c.revoked_at)}
              size={:sm}
              variant={:text}
              phx-click="revoke"
              phx-value-id={c.id}
            >
              Revoke
            </.button>
          </li>
        </ul>
      </.card>

      <.card id="bindings" title="Bindings" density={:compact} flush class="mb-4">
        <p class="px-4 pb-2" style="color:var(--muted);font-size:var(--text-small);margin:0">
          A bound transition performs an API operation when it fires. Unbound transitions move tokens as written.
        </p>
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
                <td class="ds-table__td">{binding.api_spec.name}:{binding.operation_id}</td>
                <td class="ds-table__td" style="width:0">
                  <.link phx-click="unbind" phx-value-id={binding.id} class="ds-link">Unbind</.link>
                </td>
              <% else %>
                <td class="ds-table__td" colspan="2">
                  <form id={"bind-#{t.name}"} phx-submit="bind" class="flex items-center gap-2">
                    <input type="hidden" name="transition" value={t.name} />
                    <.input
                      type="select"
                      name="operation"
                      value=""
                      prompt="choose an operation"
                      options={@operation_options}
                      required
                    />
                    <.button type="submit" size={:sm}>Bind</.button>
                  </form>
                </td>
              <% end %>
            </tr>
          </tbody>
        </table>
      </.card>

      <.code_block id="source" title="source · cpn-spec 1.0" code={@transducer.source} />
    </Layouts.app>
    """
  end

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    transducer = Transducers.get_transducer!(id)

    version = Actuator.Versions.current(transducer)

    if connected?(socket),
      do: Phoenix.PubSub.subscribe(Actuator.PubSub, Jobs.topic(transducer.name))

    {:ok,
     socket
     |> assign(:page_title, transducer.name)
     |> assign(:transducer, transducer)
     |> assign(:version, version)
     |> assign(:workbench_url, workbench_url(version))
     |> assign(:jobs, Jobs.recent(transducer))
     |> assign(:mttc, Jobs.Mttc.report(transducer))
     |> assign(:inject, to_form(%{"json" => ""}, as: :inject))
     |> assign(:caller_form, to_form(%{"name" => ""}, as: :caller))
     |> assign(:callers, Actuator.Callers.list(transducer))
     |> assign(:token, nil)
     |> assign(:net, Transducers.Transducer.net(transducer))
     |> assign(:transitions, Transducers.Transducer.net(transducer).transitions)
     |> assign_bindings(transducer)}
  end

  defp workbench_url(nil), do: nil

  defp workbench_url(version) do
    base =
      if Actuator.role() == :both, do: "", else: Application.get_env(:actuator, :peer_admin_url)

    if base &&
         (version.author_record || version.workbench_source ||
            String.contains?(version.source, "yang import ")) do
      base <> ~p"/admin/authoring?label=#{version.label}&revision=#{version.number}"
    end
  end

  defp entry_type(net, place) do
    Enum.find_value(net.places, "untyped", fn p -> p.name == place && p.type end)
  end

  defp assign_bindings(socket, transducer) do
    socket
    |> assign(:bindings, Map.new(Transducers.list_bindings(transducer), &{&1.transition, &1}))
    |> assign(
      :operation_options,
      for(
        {spec, op} <- ApiSpecs.all_operations(),
        do: {"#{spec.name}:#{op.id}", "#{spec.id}|#{op.id}"}
      )
    )
  end

  @impl true
  def handle_event("issue", %{"caller" => %{"name" => name}}, socket) do
    case Actuator.Callers.issue(socket.assigns.transducer, name) do
      {:ok, token, caller} ->
        {:noreply,
         socket
         |> assign(:token, %{name: caller.name, value: token})
         |> assign(:callers, Actuator.Callers.list(socket.assigns.transducer))
         |> assign(:caller_form, to_form(%{"name" => ""}, as: :caller))}

      {:error, changeset} ->
        {:noreply, put_flash(socket, :error, "Caller: #{inspect(changeset.errors)}")}
    end
  end

  def handle_event("revoke", %{"id" => id}, socket) do
    {:ok, _} = id |> Actuator.Callers.get!() |> Actuator.Callers.revoke()

    {:noreply,
     socket
     |> assign(:token, nil)
     |> assign(:callers, Actuator.Callers.list(socket.assigns.transducer))}
  end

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
     |> put_flash(:info, "Unbound #{binding.transition}.")}
  end

  def handle_event("inject", %{"inject" => %{"json" => json}}, socket) do
    transducer = socket.assigns.transducer

    case Jason.decode(json) do
      {:ok, token} when is_map(token) ->
        job = Jobs.enqueue(transducer, token)

        {:noreply,
         socket
         |> assign(:jobs, Jobs.recent(transducer))
         |> put_flash(:info, "Queued job #{job.id}.")}

      _ ->
        {:noreply, put_flash(socket, :error, "Token must be a JSON object.")}
    end
  end

  @impl true
  def handle_info({:job, _name, _job}, socket) do
    t = socket.assigns.transducer
    {:noreply, socket |> assign(:jobs, Jobs.recent(t)) |> assign(:mttc, Jobs.Mttc.report(t))}
  end
end
