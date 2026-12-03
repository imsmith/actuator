defmodule Actuator.Jobs.Dedupe do
  @moduledoc """
  Idempotent detections (PRD PR-07, decision S6-2): the trigger field whose
  term is `detection-id` names the detection; a repeat of that id on the same
  transducer within `dedupe_window_s` is answered with the existing run.
  """

  import Ecto.Query, only: [from: 2]

  alias Actuator.Jobs.Job
  alias Actuator.Repo
  alias Actuator.Transducers.Transducer
  alias Actuator.Versions.Version

  @doc "The detection id carried in the token, or nil when the version has no detection-id field or the token omits it."
  @spec key(Version.t(), map) :: String.t() | nil
  def key(%Version{detection_id_field: nil}, _token), do: nil

  def key(%Version{detection_id_field: field}, token) when is_map(token) do
    case Map.get(token, field) do
      value when is_binary(value) -> value
      _ -> nil
    end
  end

  @doc "A job of this transducer with that detection id, inserted within the window."
  @spec existing(Transducer.t(), String.t()) :: Job.t() | nil
  def existing(%Transducer{id: tid, dedupe_window_s: window}, key) when is_binary(key) do
    since = DateTime.add(DateTime.utc_now(), -(window || 3600), :second)

    Repo.one(
      from j in Job,
        where: j.transducer_id == ^tid and j.detection_id == ^key and j.inserted_at >= ^since,
        order_by: [asc: j.id],
        limit: 1
    )
  end
end
