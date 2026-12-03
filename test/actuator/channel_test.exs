defmodule Actuator.ChannelTest do
  use Actuator.DataCase, async: false

  alias Actuator.Channel

  setup do
    file =
      Path.join(
        System.tmp_dir!(),
        "actuator-channel-#{System.unique_integer([:positive])}/channel"
      )

    previous = Application.get_env(:actuator, Channel, [])
    Application.put_env(:actuator, Channel, Keyword.put(previous, :file, file))

    on_exit(fn ->
      Application.put_env(:actuator, Channel, previous)
      File.rm_rf!(Path.dirname(file))
    end)

    %{channel_file: file}
  end

  test "the credential is created once and kept" do
    c = Channel.credential()
    assert byte_size(c) >= 40 and c == Channel.credential()
    assert Actuator.Secrets.exists?(Channel.secret_name())
  end

  test "announce writes url and credential to the channel file with mode 600 and removes it", %{
    channel_file: path
  } do
    pid = start_supervised!({Channel.Announce, name: nil})
    assert [url, cred] = path |> File.read!() |> String.split()
    assert String.starts_with?(url, "http") and cred == Channel.credential()
    assert %File.Stat{mode: mode} = File.stat!(path)
    assert Bitwise.band(mode, 0o777) == 0o600
    assert Channel.channel_file() == path
    ref = Process.monitor(pid)
    :ok = stop_supervised!(Channel.Announce)
    assert_receive {:DOWN, ^ref, :process, ^pid, _}
    refute File.exists?(path)
  end

  test "the channel file has a default when nothing is configured" do
    Application.put_env(:actuator, Channel, [])
    assert Channel.channel_file() == "/var/lib/actuator/channel"
  end
end
