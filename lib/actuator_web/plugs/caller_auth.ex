defmodule ActuatorWeb.Plugs.CallerAuth do
  @moduledoc """
  Admits a listener request only with a credential issued for that
  transducer (PRD PR-02): `authorization: Bearer TOKEN`. Anything else is
  401 without detail, journaled as `run.rejected`. A transducer that does
  not exist falls through to the controller's 404.
  """

  import Plug.Conn

  alias Actuator.{Callers, Journal, Transducers}

  @behaviour Plug

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%Plug.Conn{path_params: %{"name" => name}} = conn, _opts) do
    case Transducers.get_by_name(name) do
      nil ->
        conn

      transducer ->
        with ["Bearer " <> token] <- get_req_header(conn, "authorization"),
             {:ok, caller} <- Callers.authenticate(token, transducer) do
          assign(conn, :caller, caller)
        else
          _ -> reject(conn, name)
        end
    end
  end

  def call(conn, _opts), do: conn

  defp reject(conn, name) do
    Journal.record!(%{
      topic: "run.rejected",
      transducer: name,
      data: %{"transducer" => name, "reason" => "401"}
    })

    conn
    |> put_status(:unauthorized)
    |> Phoenix.Controller.json(%{error: "unauthorized"})
    |> halt()
  rescue
    Journal.WriteError ->
      conn
      |> put_status(:service_unavailable)
      |> put_resp_header("retry-after", "5")
      |> Phoenix.Controller.json(%{error: "journal unavailable"})
      |> halt()
  end
end
