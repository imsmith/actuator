defmodule ActuatorWeb.ApiSpecLive.Show do
  @moduledoc "Admin view of one API spec: its operations and source."
  use ActuatorWeb, :live_view

  alias Actuator.ApiSpecs
  alias Actuator.ApiSpecs.ApiSpec

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} section={:api_specs}>
      <.breadcrumb items={[
        %{label: "API specs", navigate: ~p"/admin/api_specs"},
        %{label: @api_spec.name}
      ]} />
      <.header>
        {@api_spec.name}
        <:actions>
          <.button
            :if={Actuator.role() == :both}
            id="compose-policy"
            navigate={~p"/admin/authoring?spec=#{@api_spec.name}"}
          >Build a policy</.button>
          <.button icon="m-edit" navigate={~p"/admin/api_specs/#{@api_spec}/edit?return_to=show"}>
            Edit
          </.button>
        </:actions>
      </.header>

      <.key_value class="mb-6">
        <:item key="Base URL">{@api_spec.base_url || "none"}</:item>
        <:item key="Secret">
          <span :if={is_nil(@api_spec.secret_name)}>none</span>
          <span :if={@api_spec.secret_name}>
            {@api_spec.secret_name} · {if Actuator.Secrets.exists?(@api_spec.secret_name),
              do: "held",
              else: "not in the store"}
          </span>
        </:item>
        <:item key="Operations"><span class="ds-data">{length(@operations)}</span></:item>
      </.key_value>

      <.card title="Operations" density={:compact} flush class="mb-6">
        <table class="ds-table ds-table--compact" id="operations">
          <thead>
            <tr>
              <th scope="col" class="ds-table__th">Operation</th>
              <th scope="col" class="ds-table__th">Method</th>
              <th scope="col" class="ds-table__th">Path</th>
              <th scope="col" class="ds-table__th">Summary</th>
            </tr>
          </thead>
          <tbody>
            <tr :for={op <- @operations} id={"op-#{op.id}"} class="ds-table__row">
              <td class="ds-table__td">
                <span :if={Actuator.role() == :runtime}>{op.id}</span>
                <.link
                  :if={Actuator.role() == :both}
                  navigate={~p"/admin/authoring?spec=#{@api_spec.name}&op=#{op.id}"}
                >{op.id}</.link>
              </td>
              <td class="ds-table__td" style="text-transform:uppercase">{op.method}</td>
              <td class="ds-table__td">{op.path}</td>
              <td class="ds-table__td" style="color:var(--muted)">{op.summary}</td>
            </tr>
          </tbody>
        </table>
      </.card>

      <.code_block
        :if={byte_size(@api_spec.source) <= ApiSpec.inline_limit()}
        id="source"
        title="source · openapi"
        code={@api_spec.source}
      />
      <p :if={byte_size(@api_spec.source) > ApiSpec.inline_limit()} class="ds-label mt-4">
        {ApiSpec.describe_source(@api_spec.source)}
        <a id="source-download" href={~p"/admin/api_specs/#{@api_spec}/source"} download>
          Download the source
        </a>
      </p>
    </Layouts.app>
    """
  end

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    api_spec = ApiSpecs.get_api_spec!(id)

    {:ok,
     socket
     |> assign(:page_title, api_spec.name)
     |> assign(:api_spec, api_spec)
     |> assign(:operations, ApiSpecs.ApiSpec.operations(api_spec))}
  end
end
