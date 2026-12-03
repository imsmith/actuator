defmodule ActuatorWeb.LabelController do
  @moduledoc "The label decoder (PRD PR-06, D4): a policy label on a target answers with the policy behind it."
  use ActuatorWeb, :controller

  alias Actuator.{Transducers, Versions}

  def show(conn, %{"label" => label}) do
    case Versions.by_label(label) do
      nil ->
        conn |> put_status(:not_found) |> json(%{error: "no policy carries label #{label}"})

      v ->
        t = Transducers.get_transducer!(v.transducer_id)

        json(conn, %{
          label: v.label,
          transducer: t.name,
          version: v.number,
          statement: v.statement,
          author: v.author,
          approved_by: v.approved_by,
          status: v.status
        })
    end
  end
end
