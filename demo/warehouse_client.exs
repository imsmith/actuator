defmodule WarehouseClient do
  @moduledoc "Loopback caller for the isolated rehearsal only."
  alias Actuator.Channel.EventStream
  @warehouse "http://127.0.0.1:#{System.get_env("WAREHOUSE_PORT", "4198")}"

  def run(which) when which in ["locked", "available"] do
    %{token: token, reset: reset} = Application.fetch_env!(:actuator, :warehouse_demo)
    {ref, _} = sub = EventStream.open("quarantine-pair")

    try do
      receive do
        {:feed, ^ref, {:history, _}} -> :ok
      after
        5000 -> raise "No runtime subscription"
      end

      backup = if which == "locked", do: "D-LOCKED", else: "B-42"

      %{status: 200} =
        Req.post!(@warehouse <> "/reset", auth: {:bearer, reset}, retry: false, redirect: false)

      %{status: 202, body: %{"job" => id}} = post(token, %{primary: "A-17", backup: backup})
      status = await_terminal(ref, to_string(id))

      %{status: 200, body: %{"bins" => bins, "recent" => trace}} =
        Req.get!(@warehouse, retry: false)

      result =
        case which do
          "locked" ->
            "reversed" = status

            [
              "200 PUT A-17 available -> quarantined",
              "409 PUT D-LOCKED available -> available",
              "200 PUT A-17 quarantined -> available"
            ] = Enum.filter(trace, &String.contains?(&1, " PUT "))

            "available" = bins["A-17"]
            "available" = bins[backup]
            "Reversed · A-17 restored"

          "available" ->
            "contained" = status
            "quarantined" = bins["A-17"]
            "quarantined" = bins[backup]
            %{status: 200} = post(token, %{type: "confirmation", job: id})
            "Confirmed · both quarantined"
        end

      %{id: id, result: result, backup: backup, bins: bins, trace: trace}
    after
      EventStream.close(sub)
    end
  end

  defp post(token, json) do
    url = Application.fetch_env!(:actuator, :warehouse_demo).runtime_url

    Req.post!(url <> "/t/quarantine-pair",
      auth: {:bearer, token},
      json: json,
      retry: false,
      redirect: false
    )
  end

  defp await_terminal(ref, id) do
    receive do
      {:feed, ^ref,
       %Comn.Events.EventStruct{
         topic: "job.finished",
         correlation_id: ^id,
         data: %{status: status}
       }} ->
        status
    after
      10000 -> raise "No terminal event"
    end
  end
end
