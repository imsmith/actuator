defmodule ActuatorWeb.TransducerLive.Form do
  @moduledoc """
  Admin create/edit form. The net is reviewed on every change: the source is
  parsed, drawn with its entry place marked, and checked against the current
  version's bindings, so what a save will do is on the page before it is
  saved. A new transducer is stored disabled unless enabled on purpose.
  Dropping a `.cpn.tcl` file on the new-transducer form creates the
  transducer at once when the file alone is enough: name from the filename,
  entry place inferred from the net. Otherwise the form shows what is missing.
  """
  use ActuatorWeb, :live_view

  import ActuatorWeb.NetDiagram, only: [net: 1]

  alias Actuator.ApiSpecs.ApiSpec
  alias Actuator.Transducers
  alias Actuator.Transducers.Transducer

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} section={:transducers}>
      <div class="workflow-workspace">
        <.breadcrumb items={[
          %{label: "Transducers", navigate: ~p"/admin/transducers"},
          %{label: @page_title}
        ]} />
        <header class="workflow-heading">
          <h1>{@page_title}</h1>
          <p :if={@transducer.id} class="workflow-muted">
            <code>{@transducer.name}</code>
            · {if @transducer.enabled, do: "Enabled", else: "Disabled"}
          </p>
        </header>

        <.form for={@form} id="transducer-form" phx-change="validate" phx-submit="save">
          <div class="workflow-editor-grid">
            <section class="workflow-panel workflow-editor" aria-labelledby="workflow-source-title">
              <div class="workflow-panel-heading">
                <h2 id="workflow-source-title">Workflow source</h2>
                <code class="workflow-muted">cpn-spec 1.0</code>
              </div>

              <.input
                field={@form[:source]}
                type="textarea"
                label="Source"
                rows="19"
                spellcheck="false"
                phx-debounce="350"
                aria-describedby="source-help"
              />
              <p id="source-help" class="workflow-muted">
                {if @filename,
                  do: "Loaded #{@filename} into the editor.",
                  else: "Paste a workflow or load a file."}
              </p>
              <details class="workflow-disclosure">
                <summary>Load source from file</summary>
                <p class="workflow-muted">
                  Loading a file replaces the source in the editor. A dropped file that validates on its own is created as-is.
                </p>
                <.file_drop
                  upload={@uploads.file}
                  label="Drop a file or choose one"
                  hint={"tcl · cpn · up to #{div(@uploads.file.max_file_size, 1_000_000)} MB"}
                />
              </details>
            </section>

            <div class="workflow-editor-side">
              <section class="workflow-panel" aria-labelledby="listener-settings-title">
                <h2 id="listener-settings-title">Listener</h2>
                <.input field={@form[:name]} type="text" label="Name" autocomplete="off" />
                <.input
                  field={@form[:entry_place]}
                  type="text"
                  label="Entry place"
                  list="workflow-places"
                  autocomplete="off"
                  placeholder="defaults to the place the net reads but never writes"
                />
                <datalist id="workflow-places">
                  <option :for={place <- (@net && @net.places) || []} value={place.name} />
                </datalist>
                <p :if={@name} id="listener-preview" class="workflow-endpoint">
                  <code>POST /t/{@name}</code>
                </p>
                <.input
                  field={@form[:dedupe_window_s]}
                  type="text"
                  label="Idempotency window (seconds)"
                />
                <.input
                  field={@form[:corroboration_n]}
                  type="text"
                  label="Corroborating callers required before a relax (at least 2)"
                />
              </section>

              <section class="workflow-panel" aria-labelledby="workflow-preview-title">
                <h2 id="workflow-preview-title">Source preview</h2>
                <p id="source-status" class="workflow-muted" role="status">{@source_status}</p>
                <div
                  :if={@net}
                  class="workflow-diagram"
                  role="region"
                  aria-label="Source diagram"
                  tabindex="0"
                >
                  <.net id="source-preview" net={@net} live={false} entry_place={@entry_place} />
                </div>
                <p :if={@entry_type} class="workflow-muted">Entry type <code>{@entry_type}</code></p>
                <ul :if={@bindings != []} class="workflow-binding-list">
                  <li :for={{binding, operation} <- @bindings}>
                    <strong>{binding.transition}</strong>
                    <span>{binding.api_spec.name}:{binding.operation_id}</span>
                    <code :if={operation}>
                      {String.upcase(operation.method)} {binding.api_spec.base_url}{operation.path}
                    </code>
                    <span :if={!operation}>Operation missing from API spec</span>
                  </li>
                </ul>
                <p :if={@bindings == []} class="workflow-muted">
                  Add API bindings from the transducer after saving.
                </p>
              </section>
            </div>
          </div>

          <footer class="workflow-save">
            <div>
              <.input
                field={@form[:enabled]}
                type="checkbox"
                label="Enable listener on save"
                aria-describedby="save-consequence"
              />
              <p id="save-consequence" class="workflow-muted" aria-live="polite">
                {@save_consequence}
              </p>
            </div>
            <div class="flex flex-wrap gap-2">
              <.button navigate={return_path(@return_to, @transducer)}>Cancel</.button>
              <.button
                id="save-transducer"
                type="submit"
                variant={:primary}
                phx-disable-with="Saving…"
              >
                {@save_label}
              </.button>
            </div>
          </footer>
        </.form>
      </div>
    </Layouts.app>
    """
  end

  @impl true
  def mount(params, _session, socket) do
    {:ok,
     socket
     |> assign(return_to: return_to(params["return_to"]), filename: nil)
     |> allow_upload(:file,
       accept: :any,
       max_entries: 1,
       max_file_size: Application.fetch_env!(:actuator, :upload_limit),
       auto_upload: true,
       progress: &handle_progress/3
     )
     |> apply_action(socket.assigns.live_action, params)}
  end

  defp return_to("show"), do: "show"
  defp return_to(_), do: "index"

  defp apply_action(socket, :edit, %{"id" => id}) do
    transducer = Transducers.get_transducer!(id)

    socket
    |> assign(:page_title, "Edit transducer")
    |> assign(:transducer, transducer)
    |> assign(:bindings, inspect_bindings(transducer))
    |> review(%{})
  end

  defp apply_action(socket, :new, _params) do
    transducer = %Transducer{enabled: false}

    socket
    |> assign(:page_title, "New transducer")
    |> assign(:transducer, transducer)
    |> assign(:bindings, [])
    |> review(%{})
  end

  # sobelow_skip ["Traversal.FileModule"]
  # `path` is the temp file LiveView wrote for this upload, not user input.
  defp handle_progress(:file, %{done?: true} = entry, socket) do
    source =
      consume_uploaded_entry(socket, entry, fn %{path: path} -> {:ok, File.read!(path)} end)

    params =
      socket.assigns.form.params
      |> Map.put("source", source)
      |> Map.update("name", name_from(entry.client_name), &blank_or(&1, entry.client_name))

    socket = socket |> assign(:filename, entry.client_name) |> review(params, :validate)

    if socket.assigns.live_action == :new and socket.assigns.form.source.valid?,
      do: save_transducer(socket, :new, params),
      else: {:noreply, socket}
  end

  defp handle_progress(:file, _entry, socket), do: {:noreply, socket}

  defp blank_or("", filename), do: name_from(filename)
  defp blank_or(name, _filename), do: name

  defp name_from(filename) do
    filename |> Path.rootname() |> String.downcase() |> String.replace(~r/[^a-z0-9-]+/, "-")
  end

  @impl true
  def handle_event("validate", %{"transducer" => transducer_params}, socket) do
    {:noreply, review(socket, transducer_params, :validate)}
  end

  def handle_event("save", %{"transducer" => transducer_params}, socket) do
    save_transducer(socket, socket.assigns.live_action, transducer_params)
  end

  defp save_transducer(socket, :edit, transducer_params) do
    case Transducers.update_transducer(socket.assigns.transducer, transducer_params) do
      {:ok, transducer} ->
        {:noreply,
         socket
         |> put_flash(:info, "Saved #{transducer.name}. #{saved_state(transducer)}")
         |> push_navigate(to: return_path(socket.assigns.return_to, transducer))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, show_save_error(socket, transducer_params, changeset)}
    end
  end

  defp save_transducer(socket, :new, transducer_params) do
    case Transducers.create_transducer(Map.put_new(transducer_params, "enabled", false)) do
      {:ok, transducer} ->
        {:noreply,
         socket
         |> put_flash(:info, "Created #{transducer.name}. #{saved_state(transducer)}")
         |> push_navigate(to: ~p"/admin/transducers/#{transducer}")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, show_save_error(socket, transducer_params, changeset)}
    end
  end

  defp show_save_error(socket, params, changeset) do
    socket = review(socket, params)

    assign(socket,
      form: to_form(changeset),
      source_status: source_status(changeset, socket.assigns.net)
    )
  end

  defp inspect_bindings(transducer) do
    for binding <- Transducers.list_bindings(transducer) do
      {binding, ApiSpec.operation(binding.api_spec, binding.operation_id)}
    end
  end

  defp review(socket, params, action \\ nil) do
    %{transducer: transducer, bindings: bindings} = socket.assigns

    {changeset, net} =
      Transducers.review_transducer(transducer, params, Enum.map(bindings, &elem(&1, 0)))

    entry_place = Ecto.Changeset.get_field(changeset, :entry_place)
    enabled = Ecto.Changeset.get_field(changeset, :enabled) == true
    {save_label, save_consequence} = save_effect(transducer, enabled)

    assign(socket,
      form: to_form(changeset, action: action),
      net: net,
      name: Ecto.Changeset.get_field(changeset, :name),
      entry_place: entry_place,
      entry_type: net && Enum.find_value(net.places, &(&1.name == entry_place && &1.type)),
      source_status: source_status(changeset, net),
      save_label: save_label,
      save_consequence: save_consequence
    )
  end

  defp source_status(changeset, net) do
    cond do
      is_nil(Ecto.Changeset.get_field(changeset, :source)) ->
        "Add source to see the workflow."

      Keyword.has_key?(changeset.errors, :source) ->
        "Review the errors in the source field."

      net ->
        "Source validated. #{length(net.places)} places · #{length(net.transitions)} transitions."

      true ->
        "Review the listener fields before saving."
    end
  end

  # What a save does on the version model: a changed net deploys a new
  # version by `system`; jobs already accepted finish on theirs.
  defp save_effect(%Transducer{id: id, enabled: true}, true) when not is_nil(id),
    do:
      {"Save and redeploy",
       "A changed net deploys a new version at once. Jobs already accepted finish on theirs."}

  defp save_effect(%Transducer{enabled: true}, false),
    do: {"Save and disable", "The listener refuses new detections until enabled again."}

  defp save_effect(_transducer, true),
    do:
      {"Save and enable",
       "The listener accepts detections at once. Bound transitions can call their APIs."}

  defp save_effect(_transducer, false),
    do: {"Save disabled", "Stores the definition with its listener disabled."}

  defp saved_state(%Transducer{enabled: true}), do: "Listener enabled."
  defp saved_state(%Transducer{enabled: false}), do: "Listener disabled."

  defp return_path("show", %Transducer{id: id} = transducer) when not is_nil(id),
    do: ~p"/admin/transducers/#{transducer}"

  defp return_path(_, _transducer), do: ~p"/admin/transducers"
end
