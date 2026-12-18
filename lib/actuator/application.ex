defmodule Actuator.Application do
  @moduledoc """
  OTP application. Children, in order: telemetry, repo, DNS cluster, PubSub,
  the job worker pool (runtime role), the endpoint, the channel announcement
  (runtime role), and in dev the Busybody client that registers the
  OS-assigned port with the directory. See `Actuator.role/0`.
  """

  use Application

  @impl true
  def start(_type, _args) do
    children =
      [
        ActuatorWeb.Telemetry,
        Actuator.Repo,
        Actuator.Events,
        {DNSCluster, query: Application.get_env(:actuator, :dns_cluster_query) || :ignore},
        {Phoenix.PubSub, name: Actuator.PubSub},
        Actuator.Journal.Rejections
      ] ++
        runtime_only([Actuator.Jobs.Pool]) ++
        [ActuatorWeb.Endpoint] ++ runtime_only(announce()) ++ busybody()

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Actuator.Supervisor]
    Supervisor.start_link(children, opts)
  end

  defp runtime_only(children) do
    if Actuator.role() in [:runtime, :both], do: children, else: []
  end

  # Tests start the announcement themselves, inside the SQL sandbox. A boot
  # with no server (`mix run`, seeds) has no port to announce and must not
  # overwrite a running instance's channel file.
  defp announce do
    if Keyword.get(Actuator.Channel.config(), :announce, true) and
         Phoenix.Endpoint.server?(:actuator, ActuatorWeb.Endpoint),
       do: [Actuator.Channel.Announce],
       else: []
  end

  # busybody_client is a dev-only dep; prod and test boot without it.
  defp busybody do
    if Code.ensure_loaded?(Busybody.Client),
      do: [
        {Busybody.Client, name: busybody_name(), endpoint: ActuatorWeb.Endpoint}
      ],
      else: []
  end

  defp busybody_name do
    case Actuator.role() do
      :both -> "actuator"
      role -> "actuator-#{role}"
    end
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    ActuatorWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
