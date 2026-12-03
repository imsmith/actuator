defmodule ActuatorWeb.RunsLive.Show do
  @moduledoc """
  One run (PRD PR-13): its token, outcome, journal, corroborations and gate,
  with approval of a paused relax (PR-08) and restoration of a containment
  (PR-05) acting as a chosen principal. The context checks the capability;
  the page only shows what the chosen principal may do.
  """
  use ActuatorWeb, :live_view

  alias Actuator.{Jobs, Journal, Principals, Repo}
  alias Actuator.Jobs.{Gate, Job}

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    job = Repo.get!(Job, id) |> Repo.preload(:version)

    if connected?(socket),
      do: Phoenix.PubSub.subscribe(Actuator.PubSub, Jobs.topic(job.transducer))

    principals = Enum.map(Principals.list(), & &1.name)

    {:ok,
     socket
     |> assign(:page_title, "Run #{job.id}")
     |> assign(:principals, principals)
     |> assign(:principal, to_form(%{"name" => List.first(principals)}, as: :principal))
     |> assign(:restore, to_form(%{"reason" => ""}, as: :restore))
     |> load(job)}
  end

  defp load(socket, %Job{} = job) do
    socket
    |> assign(:job, job)
    |> assign(:entries, Journal.for_job(job.id))
    |> assign(:corroborations, Jobs.corroborations(job))
    |> assign(:gate, if(job.status == "pending_approval", do: Gate.counts(job)))
    |> assign(:in_flight, Jobs.in_flight_action(job))
  end

  defp reload(socket),
    do: load(socket, Repo.get!(Job, socket.assigns.job.id) |> Repo.preload(:version))

  defp acting(socket), do: socket.assigns.principal.params["name"] || ""

  @impl true
  def handle_event("principal", %{"principal" => %{"name" => name}}, socket),
    do: {:noreply, assign(socket, :principal, to_form(%{"name" => name}, as: :principal))}

  def handle_event("approve_relax", _params, socket) do
    by = acting(socket)

    case Jobs.approve_relax(socket.assigns.job, by) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, "Relax approved by #{by}.") |> reload()}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "#{by} does not hold approve_relax.")}

      {:error, :already_approved} ->
        {:noreply, put_flash(socket, :error, "Already approved.")}

      {:error, {:status, s}} ->
        {:noreply, put_flash(socket, :error, "The run is #{s}, not pending approval.")}
    end
  end

  def handle_event("restore", %{"restore" => %{"reason" => reason}}, socket) do
    by = acting(socket)

    case Jobs.restore(socket.assigns.job, by, reason) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, "Run restored by #{by}.") |> reload()}

      {:error, :forbidden} ->
        {:noreply, put_flash(socket, :error, "#{by} does not hold restore.")}

      {:error, :reason_required} ->
        {:noreply, put_flash(socket, :error, "A restoration needs a reason.")}

      {:error, {:status, s}} ->
        {:noreply, put_flash(socket, :error, "The run is #{s}, not contained.")}

      {:error, {:left_in_effect, left}} ->
        names = Enum.map_join(left, ", ", & &1["transition"])

        {:noreply,
         socket |> put_flash(:error, "Not restored; still in effect: #{names}.") |> reload()}
    end
  end

  @impl true
  def handle_info({:job, _name, %Job{id: id}}, %{assigns: %{job: %Job{id: id}}} = socket),
    do: {:noreply, reload(socket)}

  def handle_info({:job, _, _}, socket), do: {:noreply, socket}

  defp can?(name, capability), do: is_binary(name) and Principals.can?(name, capability)

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} section={:runs}>
      <.header>
        Run {@job.id}
        <:subtitle>
          {@job.transducer} · version {@job.version && @job.version.number} ·
          <.state_tag state={@job.status} />
        </:subtitle>
        <:actions>
          <.button navigate={~p"/admin/runs"} variant={:ghost}>All runs</.button>
        </:actions>
      </.header>

      <.key_value class="mb-4">
        <:item key="Caller">{@job.caller || "—"}</:item>
        <:item key="Detection id">{@job.detection_id || "—"}</:item>
        <:item key="Token"><code class="ds-data">{Jason.encode!(@job.token)}</code></:item>
        <:item key="In flight">{@in_flight || "—"}</:item>
        <:item key="Outcome">
          <span :if={@job.code} class="ds-data">{@job.code}</span>
          <code :if={@job.result} class="ds-data" style="word-break:break-all">{Jason.encode!(
            @job.result
          )}</code>
          <span :if={is_nil(@job.result)} style="color:var(--muted)">—</span>
        </:item>
        <:item key="Restored by">{@job.restored_by || "—"}</:item>
      </.key_value>

      <.form for={@principal} id="principal-form" phx-change="principal" class="mb-4 max-w-xs">
        <.input field={@principal[:name]} type="select" label="Acting as" options={@principals} />
      </.form>

      <.card :if={@gate} id="gate" title="Relax gate" density={:compact} class="mb-4">
        <p class="ds-label">
          {@gate.corroborations}/{@gate.required} corroborating callers
          <span :if={@gate.approved_by}> · approved by {@gate.approved_by}</span>
          <span :if={is_nil(@gate.approved_by)}> · awaiting an approve_relax principal</span>
        </p>
        <ul id="corroborations">
          <li :for={c <- @corroborations} class="ds-data">{c}</li>
        </ul>
        <.button
          :if={is_nil(@gate.approved_by)}
          id="approve-relax"
          variant={:primary}
          phx-click="approve_relax"
          disabled={not can?(@principal.params["name"], "approve_relax")}
        >
          Approve the relax as {@principal.params["name"]}
        </.button>
      </.card>

      <.card
        :if={@job.status == "contained" and can?(@principal.params["name"], "restore")}
        id="restore"
        title="Restore"
        density={:compact}
        class="mb-4"
      >
        <p class="ds-label">
          Writes every before-state back, newest first, and ends the run restored.
        </p>
        <.form for={@restore} id="restore-form" phx-submit="restore" class="flex items-end gap-2">
          <div class="grow">
            <.input
              field={@restore[:reason]}
              type="text"
              label="Reason"
              placeholder="why this containment is undone"
            />
          </div>
          <.button type="submit" variant={:primary}>Restore as {@principal.params["name"]}</.button>
        </.form>
      </.card>

      <.card id="journal" title="Journal" density={:compact} flush>
        <table class="ds-table ds-table--dense">
          <thead>
            <tr>
              <th scope="col" class="ds-table__th">At</th>
              <th scope="col" class="ds-table__th">Topic</th>
              <th scope="col" class="ds-table__th">Data</th>
            </tr>
          </thead>
          <tbody id="entries">
            <tr :for={e <- @entries} id={"entry-#{e.id}"} class="ds-table__row">
              <td class="ds-table__td ds-data">{e.event["timestamp"]}</td>
              <td class="ds-table__td ds-data">{e.topic}</td>
              <td class="ds-table__td" style="word-break:break-all">
                {Jason.encode!(e.event["data"])}
              </td>
            </tr>
          </tbody>
        </table>
      </.card>
    </Layouts.app>
    """
  end
end
