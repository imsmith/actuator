defmodule Actuator.DataModelTest do
  use ExUnit.Case, async: true

  alias Actuator.DataModel

  @yang """
  module lights {
    namespace "urn:actuator:lights";
    prefix lights;
    typedef device-id { type string; }
    typedef lamp-state { type enumeration { enum on; enum off; } }
    container trigger {
      leaf device { type device-id; }
      leaf other { type device-id; }
      leaf state { type lamp-state; }
    }
  }
  """

  test "a matching body passes; missing, extra, enum and type violations are listed" do
    assert :ok =
             DataModel.validate(@yang, %{
               "device" => "lamp-1",
               "other" => "lamp-2",
               "state" => "on"
             })

    assert {:error, v} =
             DataModel.validate(@yang, %{
               "device" => "lamp-1",
               "state" => "dim",
               "colour" => "red"
             })

    assert Enum.sort(Enum.map(v, &{&1.field, &1.message})) == [
             {"colour", "is not in the data model"},
             {"other", "is required"},
             {"state", "is not one of on, off"}
           ]

    assert {:error, [%{field: "body"}]} = DataModel.validate(@yang, [1, 2])

    assert {:error, [%{field: "device", message: "is not a string"}]} =
             DataModel.validate(@yang, %{"device" => 7, "other" => "x", "state" => "off"})
  end

  test "inet types, patterns, ranges and booleans" do
    yang = """
    module net {
      namespace "urn:actuator:net";
      prefix net;
      import ietf-inet-types { prefix inet; }
      typedef address { type inet:ip-prefix; }
      typedef host { type inet:domain-name; }
      typedef code { type string { pattern "[A-Z]{3}-[0-9]+"; } }
      typedef small { type uint8 { range "1..5"; } }
      typedef v4 { type inet:ipv4-address; }
      typedef v6 { type inet:ipv6-address; }
      typedef flag { type boolean; }
      container trigger {
        leaf addr { type address; }
        leaf host { type host; }
        leaf code { type code; }
        leaf n { type small; }
        leaf v4 { type v4; }
        leaf v6 { type v6; }
        leaf flag { type flag; }
      }
    }
    """

    good = %{
      "addr" => "10.0.0.0/8",
      "host" => "a.example",
      "code" => "INC-4471",
      "n" => 3,
      "v4" => "192.0.2.1",
      "v6" => "2001:db8::1",
      "flag" => true
    }

    assert :ok = DataModel.validate(yang, good)

    bad = %{
      "addr" => "10.0.0.1",
      "host" => "not a host",
      "code" => "x",
      "n" => 9,
      "v4" => "2001:db8::1",
      "v6" => "192.0.2.1",
      "flag" => "yes"
    }

    assert {:error, v} = DataModel.validate(yang, bad)

    assert Enum.sort(Enum.map(v, &{&1.field, &1.message})) == [
             {"addr", "is not an IP prefix"},
             {"code", "does not match [A-Z]{3}-[0-9]+"},
             {"flag", "is not a boolean"},
             {"host", "is not a domain name"},
             {"n", "is outside 1..5"},
             {"v4", "is not an IPv4 address"},
             {"v6", "is not an IPv6 address"}
           ]

    assert {:error, [%{field: "n", message: "is not an integer"}]} =
             DataModel.validate(yang, %{good | "n" => "three"})
  end
end
