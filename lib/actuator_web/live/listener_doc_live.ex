defmodule ActuatorWeb.ListenerDocLive do
  @moduledoc "Admin page: how to call each transducer, with the OpenAPI document link."
  use ActuatorWeb, :live_view

  alias Actuator.Transducers
  alias Actuator.Transducers.ListenerSpec

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} section={:listener}>
      <.header>
        Listener API
        <:subtitle>
          Every enabled transducer is one POST. Machine form: <a
            id="openapi-link"
            href={~p"/t/openapi.json"}
            class="ds-link"
          >/t/openapi.json</a>,
          bearer token.
        </:subtitle>
      </.header>

      <.state_panel :if={@transducers == []} title="No enabled transducers.">
        Enable a transducer and its endpoint appears here.
        <:action>
          <.button variant={:primary} navigate={~p"/admin/transducers"}>Transducers</.button>
        </:action>
      </.state_panel>

      <.card :for={t <- @transducers} id={"doc-#{t.name}"} density={:compact} class="mb-4">
        <div class="mb-2 flex items-center gap-4">
          <h2 style="font-size:var(--text-body)">POST /t/{t.name}</h2>
          <.state_tag state={:enabled} />
        </div>
        <.key_value density={:dense} class="mb-2">
          <:item key="Body">one token on {t.entry_place}</:item>
          <:item key="Reply">202 · job id and href to poll</:item>
        </.key_value>
        <.code_block id={"curl-#{t.name}"} title="curl" code={ListenerSpec.curl(t, @base_url)} />
      </.card>
    </Layouts.app>
    """
  end

  @impl true
  def mount(_params, _session, socket) do
    transducers = Transducers.list_enabled()

    {:ok,
     socket
     |> assign(:page_title, "Listener API")
     |> assign(:base_url, ActuatorWeb.Endpoint.public_url())
     |> assign(:transducers, transducers)}
  end
end
