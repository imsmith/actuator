defmodule ActuatorWeb.Plugs.BodyLimit do
  @moduledoc """
  Refuses a detection body larger than `:listener_body_limit` (PRD NFR-02)
  with 413, journaled as `run.rejected` reason 413. The declared
  content-length is checked first; without one, the parsed body's encoded
  size counts.
  """

  import Plug.Conn

  alias Actuator.Journal

  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(conn, _opts) do
    limit = Application.fetch_env!(:actuator, :listener_body_limit)

    if size(conn) > limit do
      name = conn.path_params["name"]

      Journal.record!(%{
        topic: "run.rejected",
        transducer: name,
        data: %{
          "transducer" => name,
          "reason" => "413",
          "caller" => conn.assigns[:caller] && conn.assigns.caller.name
        }
      })

      conn
      |> put_status(:request_entity_too_large)
      |> Phoenix.Controller.json(%{error: "body exceeds #{limit} bytes"})
      |> halt()
    else
      conn
    end
  end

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
