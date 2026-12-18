defmodule Actuator.Channel.EventStreamTest do
  use Actuator.DataCase, async: false
  alias Actuator.{Channel, Events, Journal}
  alias Actuator.Channel.EventStream
  alias Comn.Events.EventStruct

  test "relay authenticates, replays, scopes, and stops with its owner" do
    token = Channel.credential()
    first = Journal.record!(%{topic: "action.request", transducer: "door"})
    test = self()

    owner =
      start_supervised!(
        {Task,
         fn ->
           receive do
             {:start, relay} ->
               send(relay, {:authenticate, self(), token})
               forward(test)
           end
         end}
      )

    relay =
      start_supervised!(
        Supervisor.child_spec({Task, fn -> EventStream.relay(owner, "door") end}, id: :relay)
      )

    monitor = Process.monitor(relay)
    send(owner, {:start, relay})
    assert_receive {:relay, ^relay, {:history, [event]}}, 1000
    assert event["id"] == first.event["id"]
    Events.signal("listener.rejected", %{transducer: "other"})
    Events.signal("listener.accepted", %{transducer: "door"})
    assert_receive {:relay, ^relay, %EventStruct{topic: "listener.accepted"}}, 1000
    refute_received {:relay, ^relay, %EventStruct{topic: "listener.rejected"}}
    stop_supervised!(Task)
    assert_receive {:DOWN, ^monitor, :process, ^relay, :normal}, 1000
  end

  test "a bad channel credential receives no history or subscription" do
    owner = self()
    relay = start_supervised!({Task, fn -> EventStream.relay(owner, "door") end})
    monitor = Process.monitor(relay)
    send(relay, {:authenticate, owner, "wrong"})
    assert_receive {:DOWN, ^monitor, :process, ^relay, :normal}, 1000
    refute_received {:relay, ^relay, _}
  end

  test "a rolled back journal transaction cannot leak a phantom event" do
    {:ok, _} = Events.watch("door")

    assert {:error, :cancel} =
             Journal.serialized(fn ->
               Actuator.Repo.transaction(fn ->
                 Journal.record!(%{topic: "run.accepted", transducer: "door"})
                 Actuator.Repo.rollback(:cancel)
               end)
             end)

    refute_received {:event, {:actuator, "door"}, _}
  end

  defp forward(test) do
    receive do
      msg ->
        send(test, msg)
        forward(test)
    end
  end
end
