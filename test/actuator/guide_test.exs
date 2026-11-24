defmodule Actuator.GuideTest do
  @moduledoc "Every cpn example in the transducer guide must parse and validate."
  use ExUnit.Case, async: true

  alias Actuator.Transducers.Transducer

  @guide Path.expand("../../guides/writing-transducers.md", __DIR__)

  test "guide examples parse and validate" do
    examples = Regex.scan(~r/```tcl\n(.*?)```/s, File.read!(@guide), capture: :all_but_first)
    assert length(examples) >= 5

    for [src] <- examples do
      assert {:ok, net} = ExCpn.parse(src), "does not parse:\n#{src}"
      assert {:ok, _} = ExCpn.validate(net), "does not validate:\n#{src}"
      assert Transducer.entry_candidates(net) == ["inbox"], src
    end
  end
end
