defmodule ActuatorWeb.Plugs.Role do
  @moduledoc """
  Serves a route only on a node of the given role (PRD NFR-04): `only:
  :runtime` or `only: :authoring`. A `both` node serves everything. A
  route a node does not serve is 404, so the two deployables expose only
  their own surfaces.
  """

  import Plug.Conn

  @behaviour Plug

  @impl true
  def init(opts), do: Keyword.fetch!(opts, :only)

  @impl true
  def call(conn, only) do
    case Actuator.role() do
      :both -> conn
      ^only -> conn
      role -> conn |> not_served(only, role) |> halt()
    end
  end

  @doc """
  The LiveView side of the same gate: `live_session ..., on_mount: {__MODULE__, :authoring}`.
  A live navigation that lands on a page this node does not serve is sent to `/`.
  """
  def on_mount(only, _params, _session, socket) do
    case Actuator.role() do
      :both ->
        {:cont, socket}

      ^only ->
        {:cont, socket}

      role ->
        {:halt,
         socket
         |> Phoenix.LiveView.put_flash(:error, "not served here: this node is #{role}")
         |> Phoenix.LiveView.redirect(to: "/")}
    end
  end

  defp not_served(conn, only, role) do
    message = "not served here: this node is #{role}; the route belongs to #{only}"

    if json?(conn) do
      conn |> put_status(:not_found) |> Phoenix.Controller.json(%{error: message})
    else
      conn
      |> put_resp_content_type("text/html")
      |> send_resp(404, "<!doctype html><title>Not found</title><h1>#{message}</h1>")
    end
  end

  defp json?(conn) do
    Enum.any?(get_req_header(conn, "accept"), &String.contains?(&1, "json")) or
      Enum.any?(get_req_header(conn, "content-type"), &String.contains?(&1, "json")) or
      String.starts_with?(conn.request_path, ["/t/", "/channel"])
  end
end
