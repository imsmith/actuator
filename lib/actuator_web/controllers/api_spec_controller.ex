defmodule ActuatorWeb.ApiSpecController do
  @moduledoc "Downloads of a stored API spec's source, for documents too large to show inline."
  use ActuatorWeb, :controller

  alias Actuator.ApiSpecs

  @doc "GET /admin/api_specs/:id/source — the stored document as a file."
  def source(conn, %{"id" => id}) do
    spec = ApiSpecs.get_api_spec!(id)

    {ext, type} =
      case Jason.decode(spec.source) do
        {:ok, _} -> {"json", "application/json"}
        _ -> {"yaml", "application/yaml"}
      end

    conn
    |> put_resp_content_type(type)
    |> put_resp_header("content-disposition", ~s(attachment; filename="#{spec.name}.#{ext}"))
    |> send_resp(200, spec.source)
  end
end
