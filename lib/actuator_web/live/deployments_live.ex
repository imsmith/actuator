defmodule ActuatorWeb.DeploymentsLive do
  @moduledoc """
  The authoring environment's deployments page (PRD PR-19): versions here
  with approve and deploy, the channel's state, and the runs the instance
  reports back over the channel.
  """
  use ActuatorWeb, :live_view

  import Ecto.Query, only: [from: 2]

  alias Actuator.{Principals, Repo, Versions}
  alias Actuator.Channel.Client
  alias Actuator.Transducers.Transducer
  alias Actuator.Versions.Version

  alias Actuator.Channel.EventStream

  @impl true
  def mount(_params, _session, socket) do
    principals = Enum.map(Principals.list(), & &1.name)
    feed = if connected?(socket), do: EventStream.open(:runs)

    {:ok,
     socket
     |> assign(:principals, principals)
     |> assign(:principal, to_form(%{"name" => List.first(principals)}, as: :principal))
     |> assign(:feed, feed)
     |> assign(:cursor, 0)
     |> assign(:runs, %{})
     |> load_versions()
     |> load_channel()
     |> assign(:pull_error, nil)}
  end

  @impl true
  def handle_event("principal", %{"principal" => %{"name" => name}}, socket) do
    {:noreply, assign(socket, :principal, to_form(%{"name" => name}, as: :principal))}
  end

  def handle_event("approve", %{"id" => id}, socket) do
    by = socket.assigns.principal.params["name"] || ""

    case Versions.approve(Versions.get!(id), by) do
      {:ok, v} ->
        {:noreply,
         socket |> put_flash(:info, "Version #{v.number} approved by #{by}.") |> load_versions()}

      {:error, :own_version} ->
        {:noreply, put_flash(socket, :error, "#{by} cannot approve their own version.")}

      {:error, {:forbidden, who}} ->
        {:noreply, put_flash(socket, :error, "#{who} does not hold approve.")}

      {:error, :not_draft} ->
        {:noreply, put_flash(socket, :error, "Only a draft can be approved.")}

      {:error, {:unverified, reasons}} ->
        {:noreply, put_flash(socket, :error, "Not verified: " <> Enum.join(reasons, "; "))}

      {:error, {:no_snapshot, action}} ->
        {:noreply,
         put_flash(socket, :error, "action #{action} changes configuration without a snapshot")}
    end
  end

  def handle_event("deploy", %{"id" => id}, socket) do
    v = Versions.get!(id)

    case Client.deploy(v, v.approved_by || "") do
      {:ok, result} ->
        warn =
          case result["unresolved_secrets"] do
            [_ | _] = names -> " The instance does not hold: #{Enum.join(names, ", ")}."
            _ -> ""
          end

        {:noreply,
         socket
         |> put_flash(:info, "Version #{v.number} deployed.#{warn}")
         |> load_versions()
         |> pull()}

      {:error, msg} ->
        {:noreply, put_flash(socket, :error, msg)}
    end
  end

  def handle_event("refresh", _params, socket), do: {:noreply, socket |> load_channel() |> pull()}

  @impl true
  def handle_info({:feed, ref, message}, %{assigns: %{feed: {ref, _}}} = socket) do
    case message do
      :ready ->
        {:noreply, socket |> load_channel() |> pull()}

      :disconnected ->
        {:noreply, assign(socket, pull_error: "Event stream disconnected · reconnecting…")}

      %Comn.Events.EventStruct{} = event ->
        {:noreply, record_run(socket, Actuator.Events.to_map(event))}

      event ->
        {:noreply, record_run(socket, event)}
    end
  end

  def handle_info({:event, {:actuator, :runs}, event}, socket) do
    {:noreply, record_run(socket, Actuator.Events.envelope(event))}
  end

  defp record_run(socket, %{"topic" => "run." <> topic, "correlation_id" => id} = event)
       when is_binary(id) do
    run = %{
      topic: topic,
      time: event["timestamp"],
      transducer: event["metadata"]["transducer"],
      status: event["data"]["status"]
    }

    update(socket, :runs, &Map.put(&1, "jobs/" <> id, run))
  end

  defp record_run(socket, _), do: socket

  defp load_versions(socket) do
    rows =
      Repo.all(
        from v in Version,
          join: t in Transducer,
          on: t.id == v.transducer_id,
          order_by: [desc: v.id],
          select: %{v: v, transducer: t.name}
      )

    assign(socket, :versions, rows)
  end

  defp load_channel(socket) do
    assign(socket, :channel, Client.config())
  end

  # Runs of what we deployed, grouped by job: the latest topic per subject wins.
  defp pull(%{assigns: %{channel: {:error, _}}} = socket), do: assign(socket, :pull_error, nil)

  defp pull(socket) do
    case Client.journal(socket.assigns.cursor) do
      {:ok, events, cursor} ->
        runs =
          Enum.reduce(events, socket.assigns.runs, fn ce, acc ->
            case {ce["subject"], ce["type"]} do
              {"jobs/" <> _ = subject, "org.actuator.run." <> topic} ->
                Map.put(acc, subject, %{
                  topic: topic,
                  time: ce["time"],
                  transducer: String.replace_prefix(ce["source"] || "", "/t/", ""),
                  status: get_in(ce, ["data", "status"])
                })

              _ ->
                acc
            end
          end)

        updated =
          socket |> assign(:runs, runs) |> assign(:cursor, cursor) |> assign(:pull_error, nil)

        if length(events) == 500 and cursor > socket.assigns.cursor,
          do: pull(updated),
          else: updated

      {:error, msg} ->
        assign(socket, :pull_error, msg)
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} section={:deployments}>
      <.header>
        Deployments
        <:subtitle>
          Approve a draft as a principal, send an approved version over the channel, watch its runs.
        </:subtitle>
        <:actions>
          <.button id="deployments-refresh" icon="m-refresh" phx-click="refresh" variant={:ghost}>
            Refresh
          </.button>
        </:actions>
      </.header>

      <p id="channel" class="ds-label mb-4">
        <%= case @channel do %>
          <% {:ok, %{url: url, source: source}} -> %>
            Channel: {url} (from {source})
          <% {:error, msg} -> %>
            No channel: {msg}
        <% end %>
      </p>

      <.form for={@principal} id="principal-form" phx-change="principal" class="mb-4 max-w-xs">
        <.input field={@principal[:name]} type="select" label="Acting as" options={@principals} />
      </.form>

      <.table id="versions" rows={@versions} row_id={fn %{v: v} -> "version-#{v.id}" end}>
        <:col :let={%{transducer: name}} label="Transducer">{name}</:col>
        <:col :let={%{v: v}} label="Version">{v.number}</:col>
        <:col :let={%{v: v}} label="Status">{v.status}</:col>
        <:col :let={%{v: v}} label="Label"><code class="ds-data select-all">{v.label}</code></:col>
        <:col :let={%{v: v}} label="Author">{v.author}</:col>
        <:col :let={%{v: v}} label="Approved by">{v.approved_by}</:col>
        <:action :let={%{v: v}}>
          <.link
            :if={v.author_record || v.workbench_source || String.contains?(v.source, "yang import ")}
            id={"open-version-#{v.id}"}
            navigate={~p"/admin/authoring?version=#{v.id}"}
            class="text-sky-400 hover:underline"
          >Open in workbench</.link>
          <.button
            :if={v.status == "draft"}
            id={"approve-#{v.id}"}
            size={:sm}
            phx-click="approve"
            phx-value-id={v.id}
          >
            Approve
          </.button>
          <.button
            :if={v.status == "approved"}
            id={"deploy-#{v.id}"}
            size={:sm}
            variant={:primary}
            phx-click="deploy"
            phx-value-id={v.id}
          >
            Deploy
          </.button>
        </:action>
        <:empty>
          <.state_panel title="No versions yet.">
            Accept a policy in the authoring session.
          </.state_panel>
        </:empty>
      </.table>

      <.header>
        Remote runs
        <:subtitle>From the instance's journal, over the channel.</:subtitle>
      </.header>
      <p :if={@pull_error} id="pull-error" class="ds-label text-error">{@pull_error}</p>
      <ul id="remote-runs">
        <li
          :for={{subject, run} <- Enum.sort_by(@runs, &elem(&1, 0), :desc)}
          id={"run-#{String.replace(subject, "/", "-")}"}
        >
          {subject} · {run.transducer} · {run.topic}{if run.status, do: " (#{run.status})", else: ""} · {run.time}
        </li>
      </ul>
    </Layouts.app>
    """
  end
end
