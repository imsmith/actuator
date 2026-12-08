defmodule Actuator.Authoring.NamespacesTest do
  use ExUnit.Case, async: true

  alias Actuator.Authoring.Namespaces

  test "prefix gives the namespace; without one the name is reduced" do
    assert Namespaces.of("avx-common", "avx") == "AVX"
    assert Namespaces.of("openconfig-bfd", nil) == "BFD"
    assert Namespaces.of("ietf-inet-types", nil) == "INET"
    assert Namespaces.of("my-thing", "my-p") == "MY_P"
  end

  test "the table maps namespaces to their source; overrides win; a collision is a lint" do
    {table, []} =
      Namespaces.table([%{name: "avx-common", prefix: "avx"}], %{name: "home"}, %{
        "avx-common" => "AVIATRIX"
      })

    assert table == %{"HOME" => "home", "AVIATRIX" => "avx-common"}
    {table, [lint]} = Namespaces.table([%{name: "a-x", prefix: "home"}], %{name: "home"}, %{})
    assert table == %{"HOME" => "home"}
    assert lint.msg =~ "HOME" and lint.msg =~ "a-x"
  end
end
