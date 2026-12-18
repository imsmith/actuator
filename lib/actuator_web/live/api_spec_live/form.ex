defmodule ActuatorWeb.ApiSpecLive.Form do
  @moduledoc "Admin create/edit form for an OpenAPI 3 document."
  use ActuatorWeb, :live_view

  alias Actuator.ApiSpecs
  alias Actuator.ApiSpecs.ApiSpec

  # A source above this is held server-side and summarised, never round-tripped through the textarea.
  @inline_limit ApiSpec.inline_limit()

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} section={if @live_action == :import, do: :authoring, else: :api_specs}>
      <.breadcrumb items={[
        if(@live_action == :import,
          do: %{label: "Authoring", navigate: ~p"/admin/authoring?spec=lamp"},
          else: %{label: "API specs", navigate: ~p"/admin/api_specs"}
        ),
        %{label: @page_title}
      ]} />
      <.header>{@page_title}</.header>

      <.form
        for={@form}
        id="api_spec-form"
        phx-change="validate"
        phx-submit="save"
        style="max-width:72ch"
      >
        <.fieldset
          legend="Document"
          hint="An OpenAPI 3 document, JSON or YAML. Base URL defaults to the first server in the spec."
        >
          <.input field={@form[:name]} type="text" label="Name" />
          <.file_drop
            upload={@uploads.file}
            label="Drop a spec or choose a file"
            hint={"json · yaml · up to #{div(@uploads.file.max_file_size, 1_000_000)} MB"}
          />
          <.input
            :if={inline?(@form)}
            field={@form[:source]}
            type="textarea"
            label="Source"
            rows="18"
            spellcheck="false"
          />
          <p :if={@reading} id="api_spec-reading" class="ds-label" role="status">
            <.mark name="m-refresh" size={12} />
            Reading {@reading.name} ({Float.round(@reading.size / 1_000_000, 1)} MB)…
            a large YAML document takes a while; the page stays live.
          </p>
          <p :if={!inline?(@form) and !@reading} id="api_spec-source-summary" class="ds-label">
            {ApiSpec.describe_source(source_of(@form))} Upload another file to replace it.
          </p>
        </.fieldset>
        <.fieldset
          :if={@live_action != :import}
          legend="Calls"
          hint="The secret is unlocked per call and sent as Authorization. Its value is locked on save and never shown again."
        >
          <.input
            field={@form[:base_url]}
            type="text"
            label="Base URL"
            placeholder="from spec servers"
          />
          <.input
            field={@form[:secret_name]}
            type="text"
            label="Secret name"
            placeholder="fw-prod-token"
          />
          <.input
            field={@form[:secret_value]}
            type="password"
            label="Secret value"
            placeholder="Bearer …"
          />
        </.fieldset>
        <footer class="mt-4 flex justify-end gap-2">
          <.button navigate={return_path(@return_to, @api_spec)}>Cancel</.button>
          <.button
            type="submit"
            variant={:primary}
            icon="m-check"
            phx-disable-with="Saving"
            disabled={@reading != nil}
          >
            {if @live_action == :import, do: "Import and choose operation", else: "Save"}
          </.button>
        </footer>
      </.form>
    </Layouts.app>
    """
  end

  @impl true
  def mount(params, _session, socket) do
    {:ok,
     socket
     |> assign(:return_to, return_to(params["return_to"]))
     |> assign(:reading, nil)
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

  defp apply_action(socket, :import, params) do
    socket
    |> apply_action(:new, params)
    |> assign(return_to: "compose", page_title: "Import OpenAPI")
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    api_spec = ApiSpecs.get_api_spec!(id)

    socket
    |> assign(:page_title, "Edit API spec")
    |> assign(:api_spec, api_spec)
    |> assign(:form, to_form(ApiSpecs.change_api_spec(api_spec)))
  end

  defp apply_action(socket, :new, _params) do
    api_spec = %ApiSpec{}

    socket
    |> assign(:page_title, "New API spec")
    |> assign(:api_spec, api_spec)
    |> assign(:form, to_form(ApiSpecs.change_api_spec(api_spec)))
  end

  # sobelow_skip ["Traversal.FileModule"]
  # `path` is the temp file LiveView wrote for this upload, not user input.
  # Reading a provider's document can take tens of seconds (YAML); the page
  # says so and stays live while a task does it.
  defp handle_progress(:file, %{done?: true} = entry, socket) do
    source =
      consume_uploaded_entry(socket, entry, fn %{path: path} -> {:ok, File.read!(path)} end)

    params =
      socket.assigns.form.params
      |> Map.put("source", source)
      |> Map.update("name", name_from(entry.client_name), &blank_or(&1, entry.client_name))

    api_spec = socket.assigns.api_spec

    {:noreply,
     socket
     |> assign(:reading, %{name: entry.client_name, size: byte_size(source)})
     |> start_async(:read, fn -> ApiSpecs.change_api_spec(api_spec, params) end)}
  end

  defp handle_progress(:file, _entry, socket), do: {:noreply, socket}

  defp blank_or("", filename), do: name_from(filename)
  defp blank_or(name, _filename), do: name

  defp name_from(filename) do
    filename |> Path.rootname() |> String.downcase() |> String.replace(~r/[^a-z0-9-]+/, "-")
  end

  # The textarea is absent for a large source, so the params carry none: the one we hold stands.
  defp with_source(params, socket) do
    case params do
      %{"source" => s} when is_binary(s) and s != "" ->
        params

      _ ->
        case source_of(socket.assigns.form) || socket.assigns.api_spec.source do
          nil -> params
          source -> Map.put(params, "source", source)
        end
    end
  end

  defp source_of(%Phoenix.HTML.Form{params: params, data: data}),
    do: params["source"] || Map.get(data, :source)

  defp inline?(form) do
    case source_of(form) do
      source when is_binary(source) -> byte_size(source) <= @inline_limit
      _ -> true
    end
  end

  @impl true
  def handle_async(:read, {:ok, changeset}, socket) do
    {:noreply,
     socket |> assign(:reading, nil) |> assign(form: to_form(changeset, action: :validate))}
  end

  def handle_async(:read, {:exit, reason}, socket) do
    {:noreply,
     socket
     |> assign(:reading, nil)
     |> put_flash(:error, "The document could not be read: #{inspect(reason)}")}
  end

  @impl true
  def handle_event("validate", %{"api_spec" => api_spec_params}, socket) do
    api_spec_params = with_source(api_spec_params, socket)

    changeset =
      socket.assigns.api_spec
      |> ApiSpecs.change_api_spec(api_spec_params)
      # The value is validated but never rendered back into the page.
      |> Ecto.Changeset.delete_change(:secret_value)
      |> then(&%{&1 | params: Map.delete(&1.params, "secret_value")})

    {:noreply, assign(socket, form: to_form(changeset, action: :validate))}
  end

  def handle_event("save", %{"api_spec" => api_spec_params}, socket) do
    save_api_spec(socket, socket.assigns.live_action, with_source(api_spec_params, socket))
  end

  defp save_api_spec(socket, :edit, api_spec_params) do
    case ApiSpecs.update_api_spec(socket.assigns.api_spec, api_spec_params) do
      {:ok, api_spec} ->
        {:noreply,
         socket
         |> put_flash(:info, "Saved #{api_spec.name}.")
         |> push_navigate(to: return_path(socket.assigns.return_to, api_spec))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset))}
    end
  end

  defp save_api_spec(socket, :import, params),
    do: save_api_spec(socket, :new, Map.take(params, ["source", "name"]))

  defp save_api_spec(socket, :new, api_spec_params) do
    case ApiSpecs.create_api_spec(api_spec_params) do
      {:ok, api_spec} ->
        {:noreply,
         socket
         |> put_flash(:info, "Created #{api_spec.name}.")
         |> push_navigate(to: return_path(socket.assigns.return_to, api_spec))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset))}
    end
  end

  defp return_path("compose", %{id: nil}), do: ~p"/admin/authoring?spec=lamp"
  defp return_path("compose", spec), do: ~p"/admin/authoring?spec=#{spec.name}"
  defp return_path("index", _api_spec), do: ~p"/admin/api_specs"
  defp return_path("show", api_spec), do: ~p"/admin/api_specs/#{api_spec}"
end
