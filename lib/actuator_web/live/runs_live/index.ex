defmodule ActuatorWeb.RunsLive.Index do
  @moduledoc "Every run with its live state, the action in flight and pending approvals (PRD PR-13)."
  use ActuatorWeb, :live_view

  alias Actuator.Jobs
  alias Actuator.Jobs.Gate

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Phoenix.PubSub.subscribe(Actuator.PubSub, Jobs.all_topic())
    {:ok, socket |> assign(:page_title, "Runs") |> load()}
  end

  @impl true
  def handle_info({:job, _name, _job}, socket), do: {:noreply, load(socket)}
  def handle_info(_other, socket), do: {:noreply, socket}

  defp load(socket) do
    rows =
      for job <- Jobs.all_recent() do
        %{
          job: job,
          in_flight:
            if(job.status in ["running", "pending_approval"], do: Jobs.in_flight_action(job)),
          gate: if(job.status == "pending_approval", do: Gate.counts(job))
        }
      end

    assign(socket, :rows, rows)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} section={:runs}>
      <.header>
        Runs
        <:subtitle>
          Every detection as it is queued, run, paused for approval, and finished. A run opens to its journal.
        </:subtitle>
      </.header>

      <.table id="runs" rows={@rows} row_id={fn %{job: j} -> "run-#{j.id}" end}>
        <:col :let={%{job: j}} label="Run">
          <.link navigate={~p"/admin/runs/#{j.id}"} class="ds-data">{j.id}</.link>
        </:col>
        <:col :let={%{job: j}} label="Transducer">{j.transducer}</:col>
        <:col :let={%{job: j}} label="Version">{j.version && j.version.number}</:col>
        <:col :let={%{job: j}} label="Caller">{j.caller}</:col>
        <:col :let={%{job: j}} label="Detection">{j.detection_id}</:col>
        <:col :let={%{job: j}} label="State"><.state_tag state={j.status} /></:col>
        <:col :let={%{in_flight: a}} label="In flight">
          <span :if={a} class="ds-data">{a}</span>
          <span :if={is_nil(a)} style="color:var(--muted)">—</span>
        </:col>
        <:col :let={%{gate: g}} label="Gate">
          <span :if={g} class="ds-data">
            {g.corroborations}/{g.required}<span :if={g.approved_by}> · {g.approved_by}</span>
          </span>
        </:col>
        <:col :let={%{job: j}} label="Finished">{j.finished_at}</:col>
        <:empty>
          <.state_panel title="No runs yet.">
            Every POST to a listener appears here.
          </.state_panel>
        </:empty>
      </.table>
    </Layouts.app>
    """
  end
end
