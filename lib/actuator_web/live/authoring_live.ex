defmodule ActuatorWeb.AuthoringLive do
  @moduledoc """
  The authoring session (PRD PR-01): the policy document on the left, its
  projection on the right, re-derived on every edit. Accepting a clean
  projection creates the transducer, its data model and its bindings.
  """
  use ActuatorWeb, :live_view

  alias Actuator.Authoring.{Catalog, Session}

  @starting_document """
  # Lights

  When the SOC says a lamp should change, set it.

  ```trigger
  device: device-id
  state: lamp-state
  ```

  ```action set
  fire lamp setState
  snapshot getDevice
  effect tighten
  id: $device
  ```
  """

  @tabs [
    %{id: "statement", label: "Statement"},
    %{id: "trigger", label: "Trigger"},
    %{id: "yang", label: "Data model"},
    %{id: "net", label: "Action model"},
    %{id: "templates", label: "Templates"},
    %{id: "simulation", label: "Simulation"},
    %{id: "diagnostics", label: "Diagnostics"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    catalog = Catalog.load(Catalog.default_path())

    {:ok,
     socket
     |> assign(:page_title, "Authoring")
     |> assign(:catalog, catalog)
     |> assign(:source, @starting_document)
     |> assign(:tab, "statement")
     |> assign(:principals, Enum.map(Actuator.Principals.list(), & &1.name))
     |> assign(
       :accept,
       to_form(%{"name" => "", "author" => "", "artifacts_dir" => default_artifacts_dir()},
         as: :accept
       )
     )
     |> evaluate()}
  end

  @impl true
  def handle_event("evaluate", %{"source" => source}, socket) do
    {:noreply, socket |> assign(:source, source) |> evaluate()}
  end

  def handle_event("tab", %{"id" => id}, socket), do: {:noreply, assign(socket, :tab, id)}

  def handle_event("reload", _params, socket) do
    {:noreply,
     socket |> assign(:catalog, Catalog.load(socket.assigns.catalog.path)) |> evaluate()}
  end

  def handle_event("accept", %{"accept" => %{"name" => name} = accept}, socket) do
    author = accept["author"] || List.first(socket.assigns.principals) || "system"
    dir = accept["artifacts_dir"] |> to_string() |> String.trim()
    opts = [author: author] ++ if(dir == "", do: [], else: [artifacts_dir: Path.join(dir, name)])

    case Session.accept(socket.assigns.projection, name, socket.assigns.catalog, opts) do
      {:ok, version} ->
        {:noreply,
         socket
         |> put_flash(:info, "Accepted #{name} as draft version #{version.number}.")
         |> push_navigate(to: ~p"/admin/transducers/#{version.transducer_id}")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, put_flash(socket, :error, first_error(changeset))}

      {:error, [first | _]} ->
        {:noreply, put_flash(socket, :error, first)}
    end
  end

  defp first_error(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {msg, _} -> msg end)
    |> Enum.map_join("; ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)
  end

  defp evaluate(socket) do
    assign(socket, :projection, Session.evaluate(socket.assigns.source, socket.assigns.catalog))
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :tabs, tabs_with_counts(assigns.projection))

    ~H"""
    <Layouts.app flash={@flash} section={:authoring}>
      <.breadcrumb items={[%{label: "Authoring"}]} />
      <.header>
        Authoring
        <:actions>
          <.button id="authoring-reload" icon="m-refresh" phx-click="reload" variant={:ghost}>
            Reload catalog
          </.button>
        </:actions>
      </.header>

      <div class="grid gap-4" style="grid-template-columns: repeat(auto-fit, minmax(28rem, 1fr))">
        <.card id="authoring-document" title="Policy document" density={:compact}>
          <form id="authoring-source-form" phx-change="evaluate">
            <textarea
              id="authoring-source"
              name="source"
              class="ds-input ds-textarea"
              rows="28"
              spellcheck="false"
              phx-debounce="150"
              style="font-family: var(--font-mono, monospace); width: 100%"
            >{@source}</textarea>
          </form>
          <p id="authoring-elapsed" class="ds-label mt-2">
            evaluated in {@projection.elapsed_ms} ms · catalog {@catalog.path}
            <span :if={@catalog.skipped != []}> · {length(@catalog.skipped)} catalog files skipped</span>
          </p>
        </.card>

        <.card id="authoring-projection" title="Projection" density={:compact}>
          <.tabs
            id="authoring-tabs"
            tabs={@tabs}
            active={@tab}
            select="tab"
            class="mb-3"
            style="overflow-x:auto"
          />

          <section id="authoring-statement" hidden={@tab != "statement"}>
            <p style="white-space: pre-wrap">{@projection.statement}</p>
          </section>

          <section id="authoring-trigger" hidden={@tab != "trigger"}>
            <p class="ds-label mb-2">POST /t/&lt;name&gt; with</p>
            <pre class="ds-data" style="white-space:pre;overflow-x:auto" phx-no-curly-interpolation><%= Jason.encode!(@projection.sample, pretty: true) %></pre>
          </section>

          <section id="authoring-yang" hidden={@tab != "yang"}>
            <pre class="ds-data" style="white-space:pre;overflow-x:auto" phx-no-curly-interpolation><%= @projection.yang_source %></pre>
          </section>

          <section id="authoring-net" hidden={@tab != "net"}>
            <div id="authoring-net-diagram">
              <.net
                :if={@projection.net}
                id="authoring-net-svg"
                net={@projection.net}
                marking={(@projection.simulation || %{marking: %{}}).marking}
                bindings={template_labels(@projection)}
              />
              <p :if={is_nil(@projection.net)} class="ds-label">
                The net does not parse; see Diagnostics.
              </p>
            </div>
            <pre
              id="authoring-net-source"
              class="ds-data mt-3"
              style="white-space:pre;overflow-x:auto"
              phx-no-curly-interpolation
            ><%= @projection.net_source %></pre>
          </section>

          <section id="authoring-templates" hidden={@tab != "templates"}>
            <.state_panel :if={@projection.templates == []} title="No actions yet." />
            <div :for={{action, template, bindings, snapshot} <- @projection.templates} class="mb-3">
              <p class="ds-label">
                {action.name} · {action.effect}
                <span :if={snapshot}> · snapshot {String.upcase(snapshot.method)} {snapshot.path}</span>
              </p>
              <p :if={is_nil(template)} style="color:var(--muted)">
                no template: the spec or operation is not in the catalog
              </p>
              <div :if={template}>
                <p class="ds-data" style="white-space:pre;overflow-x:auto">
                  {String.upcase(template.method)} {template.path}
                </p>
                <ul>
                  <li
                    :for={slot <- template.slots}
                    class="ds-data"
                    style="white-space:pre;overflow-x:auto"
                  >
                    {slot.name} ({slot.in}) ← {bindings[slot.name] && "$" <> bindings[slot.name]}
                    <span :if={is_nil(bindings[slot.name])} style="color:var(--muted)">no binding</span>
                  </li>
                </ul>
              </div>
            </div>
          </section>

          <section id="authoring-simulation" hidden={@tab != "simulation"}>
            <.state_panel :if={is_nil(@projection.simulation)} title="Nothing to simulate." />
            <ol :if={@projection.simulation}>
              <li :for={step <- @projection.simulation.fired} class="mb-2">
                <span class="ds-label">{step.transition}</span>
                <pre
                  :if={step.snapshot}
                  class="ds-data"
                  style="white-space:pre;overflow-x:auto"
                  phx-no-curly-interpolation
                >snapshot  <%= String.upcase(step.snapshot.method) %> <%= step.snapshot.path %></pre>
                <pre
                  :if={step.request}
                  class="ds-data"
                  style="white-space:pre;overflow-x:auto"
                  phx-no-curly-interpolation
                >change    <%= String.upcase(step.request.method) %> <%= step.request.path %><%= if step.request.body do %>
    <%= Jason.encode!(step.request.body) %><% end %></pre>
                <pre
                  :if={step.reversal}
                  class="ds-data"
                  style="white-space:pre;overflow-x:auto"
                  phx-no-curly-interpolation
                >reversal  <%= String.upcase(step.reversal.method) %> <%= step.reversal.path %><%= if step.reversal.body do %>
    <%= Jason.encode!(step.reversal.body) %><% end %></pre>
                <p :if={step.unfilled != []} style="color:var(--muted)">
                  unfilled: {Enum.join(step.unfilled, ", ")}
                </p>
                <p :if={is_nil(step.request) and step.unfilled == []} style="color:var(--muted)">
                  no request: nothing bound
                </p>
              </li>
            </ol>
          </section>

          <section id="authoring-diagnostics" hidden={@tab != "diagnostics"}>
            <p :if={@projection.diagnostics == []} style="color:var(--muted)">Nothing to report.</p>
            <ul :if={@projection.diagnostics != []}>
              <li :for={d <- @projection.diagnostics}>{d}</li>
            </ul>
          </section>

          <:footer>
            <.form
              for={@accept}
              id="authoring-accept-form"
              phx-submit="accept"
              class="flex items-end gap-2"
            >
              <div class="grow">
                <.input
                  field={@accept[:name]}
                  id="authoring-name"
                  type="text"
                  label="Transducer name"
                  placeholder="lights"
                />
              </div>
              <div>
                <.input
                  field={@accept[:author]}
                  id="principal"
                  type="select"
                  label="As principal"
                  options={@principals}
                />
              </div>
              <div class="grow">
                <.input
                  field={@accept[:artifacts_dir]}
                  id="authoring-artifacts-dir"
                  type="text"
                  label="Artifacts directory"
                />
              </div>
              <.button id="authoring-accept" type="submit" disabled={@projection.diagnostics != []}>
                Accept
              </.button>
            </.form>
          </:footer>
        </.card>
      </div>
    </Layouts.app>
    """
  end

  defp tabs_with_counts(projection) do
    Enum.map(@tabs, fn
      %{id: "diagnostics"} = t when projection.diagnostics != [] ->
        Map.put(t, :count, length(projection.diagnostics))

      t ->
        t
    end)
  end

  defp template_labels(projection) do
    for {action, %{} = template, _, _} <- projection.templates, into: %{} do
      {action.name, "#{template.spec}:#{template.operation}"}
    end
  end

  defp default_artifacts_dir do
    Application.get_env(:actuator, Actuator.Authoring, []) |> Keyword.get(:artifacts_path, "")
  end
end
