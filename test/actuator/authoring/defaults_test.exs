defmodule Actuator.Authoring.DefaultsTest do
  use ExUnit.Case, async: true

  alias Actuator.Authoring.Defaults

  test "defaults load and the code template parses as Anemos with no policies" do
    assert Defaults.grammar() =~ "statement = \"WHEN\""
    assert Defaults.reading() =~ "=>"
    assert Defaults.policy() =~ "{{sym}}"
    assert Defaults.code() =~ "context actuator.{{pkg_id}}"
    assert {:ok, _} = Anemos.Parser.parse("rule x {\n  context actuator.x\n}\n")
  end
end
