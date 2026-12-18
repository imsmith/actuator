defmodule Actuator.Channel.EventStream do
  @moduledoc """
  A subscription owned by the calling process. A trusted runtime can relay
  Comn events over Erlang distribution. Unclustered nodes keep one authenticated
  HTTP response open. Only a broken connection schedules a reconnect.
  """
  alias Actuator.{Channel, Events}
  alias Actuator.Channel.Client

  def open(scope) do
    owner = self()
    ref = make_ref()

    if Actuator.role() == :authoring do
      {:ok, pid} =
        Task.start(fn ->
          monitor = Process.monitor(owner)
          connect({owner, ref, monitor, scope}, 250)
        end)

      {ref, pid}
    else
      Events.watch(scope)
      send(owner, {:feed, ref, :ready})
      {ref, {:local, scope}}
    end
  end

  def close(nil), do: :ok
  def close({_, {:local, scope}}), do: Events.unwatch(scope)
  def close({_ref, pid}), do: Process.exit(pid, :shutdown)

  defp connect({owner, ref, monitor, scope} = sub, delay) do
    result =
      with {:ok, c} <- Client.config() do
        case Channel.config()[:runtime_node] || Application.get_env(:actuator, :runtime_node) do
          nil -> http(sub, c, scope)
          runtime -> distributed(sub, runtime, c.credential)
        end
      end

    unless result == :stop do
      send(owner, {:feed, ref, :disconnected})

      receive do
        {:DOWN, ^monitor, :process, _, _} -> :ok
      after
        delay -> connect(sub, min(delay * 2, 10_000))
      end
    end
  end

  defp deliver({owner, ref, _, _}, message), do: send(owner, {:feed, ref, message})

  defp distributed({_, _, _, scope} = sub, runtime, token) do
    {pid, monitor} = Node.spawn_monitor(runtime, __MODULE__, :relay, [self(), scope])
    send(pid, {:authenticate, self(), token})
    forward(sub, pid, monitor)
  end

  defp forward({_owner, _ref, monitor, _} = sub, pid, remote) do
    receive do
      {:DOWN, ^monitor, :process, _, _} ->
        :stop

      {:DOWN, ^remote, :process, _, _} ->
        :retry

      {:relay, ^pid, message} ->
        deliver(sub, message)
        forward(sub, pid, remote)
    end
  end

  @doc false
  def relay(client, scope) do
    monitor = Process.monitor(client)

    receive do
      {:authenticate, ^client, token} ->
        if Actuator.role() in [:both, :runtime] and
             Plug.Crypto.secure_compare(token, Channel.credential()) do
          Events.watch(scope)
          initial = if scope == :runs, do: :ready, else: {:history, Events.recent(scope)}
          send(client, {:relay, self(), initial})
          relay_loop(client, monitor, scope)
        end
    after
      5000 -> :timeout
    end
  end

  defp relay_loop(client, monitor, scope) do
    receive do
      {:DOWN, ^monitor, :process, _, _} ->
        :ok

      {:event, {:actuator, ^scope}, event} ->
        send(client, {:relay, self(), Events.enrich(event)})
        relay_loop(client, monitor, scope)
    end
  end

  defp http(sub, c, scope) do
    params = if scope == :runs, do: [runs: true], else: [transducer: scope]

    opts = [
      url: c.url <> "/channel/events/stream",
      auth: {:bearer, c.credential},
      params: params,
      into: :self,
      retry: false,
      redirect: false,
      receive_timeout: 45_000
    ]

    case Req.get(Keyword.merge(opts, Application.get_env(:actuator, :channel_req_options, []))) do
      {:ok, %Req.Response{body: %Req.Response.Async{}} = response} ->
        try do
          if response.status == 200, do: receive_http(sub, response, "")
        after
          Req.cancel_async_response(response)
        end

      _ ->
        :retry
    end
  end

  defp receive_http({_owner, _ref, monitor, _} = sub, response, rest) do
    receive do
      {:DOWN, ^monitor, :process, _, _} ->
        :stop

      message ->
        case Req.parse_message(response, message) do
          {:ok, [data: data]} ->
            [partial | lines] = :binary.split(rest <> data, "\n", [:global]) |> Enum.reverse()

            for line <- Enum.reverse(lines), line != "" do
              case Jason.decode(line) do
                {:ok, "ready"} ->
                  deliver(sub, :ready)

                {:ok, %{"history" => events}} when is_list(events) ->
                  deliver(sub, {:history, events})

                {:ok, %{"id" => _} = event} ->
                  deliver(sub, event)

                _ ->
                  :ignore
              end
            end

            receive_http(sub, response, partial)

          :unknown ->
            receive_http(sub, response, rest)

          _ ->
            :retry
        end
    end
  end
end
