defmodule ActuatorWeb.Plugs.BodyLimit do
  @moduledoc """
  Refuses a detection body larger than `:listener_body_limit` (PRD NFR-02)
  with 413, journaled as `run.rejected` reason 413 when the transducer
  exists. In the endpoint, before the parsers, the declared content-length
  is checked so nothing is read; in the router, after authentication, the
  parsed body's encoded size counts for a request that declared none.
  """

  import Plug.Conn

  alias Actuator.{Journal, Transducers}

  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%Plug.Conn{method: "POST", path_info: ["t", name]} = conn, _opts) do
    limit = Application.fetch_env!(:actuator, :listener_body_limit)

    if size(conn) > limit do
      if Transducers.get_by_name(name) do
        Journal.Rejections.record(name, "413", %{
          "caller" => conn.assigns[:caller] && conn.assigns.caller.name
        })
      end

      conn
      |> put_status(:request_entity_too_large)
      |> Phoenix.Controller.json(%{error: "body exceeds #{limit} bytes"})
      |> halt()
    else
      conn
    end
  rescue
    Journal.WriteError ->
      conn
      |> put_status(:service_unavailable)
      |> put_resp_header("retry-after", "5")
      |> Phoenix.Controller.json(%{error: "journal unavailable"})
      |> halt()
  end

  def call(conn, _opts), do: conn

  defp size(conn) do
    case get_req_header(conn, "content-length") do
      [declared] ->
        case Integer.parse(declared) do
          {n, ""} -> n
          _ -> encoded_size(conn)
        end

      _ ->
        encoded_size(conn)
    end
  end

  defp encoded_size(%{body_params: %Plug.Conn.Unfetched{}}), do: 0
  defp encoded_size(%{body_params: params}), do: byte_size(Jason.encode!(params))
end
