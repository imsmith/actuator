defmodule Actuator.Transducers.ShippingNetTest do
  use ExUnit.Case, async: true

  alias ExCpn.Marking

  @source Path.expand("../../../demo/shipping.cpn.tcl", __DIR__)
  @order %{"order_id" => "order-1"}
  @reservation Map.put(@order, "reservation_id", "reservation-1")

  setup do
    assert {:ok, net} = ExCpn.parse(File.read!(@source))
    assert {:ok, ^net} = ExCpn.validate(net)
    %{net: net}
  end

  test "either reply can arrive first, and both are needed to allow a label", %{net: net} do
    approval = {"address-approved", @order}
    reservation = {"stock-reserved", @reservation}

    for [first, second] <- [[approval, reservation], [reservation, approval]] do
      marking = net |> start_order() |> deliver(net, first)
      assert marking["ready-to-label"] == []

      marking = deliver(marking, net, second)
      assert marking["ready-to-label"] == [@reservation]
      assert marking["release-request"] == []
      assert marking["corrected"] == []
    end
  end

  test "an approval for a different order cannot satisfy the join", %{net: net} do
    marking =
      net
      |> start_order()
      |> deliver(net, {"stock-reserved", @reservation})
      |> deliver(net, {"address-approved", %{"order_id" => "order-2"}})

    assert marking["ready-to-label"] == []
    assert marking["reservation"] == [@reservation]
  end

  test "an address refusal before dispatch leaves no reservation to release", %{net: net} do
    marking =
      net
      |> Marking.initial()
      |> Marking.put("inbox", @order)
      |> Marking.put("address-refused", @order)
      |> run(net)

    assert marking["corrected"] == [@order]
    assert marking["reservation-pending"] == []
    assert marking["release-request"] == []
  end

  test "a stock refusal confirms there is no reservation to release", %{net: net} do
    marking = net |> start_order() |> deliver(net, {"stock-refused", @order})

    assert marking["corrected"] == [@order]
    assert marking["release-request"] == []
  end

  test "a delivered deadline takes precedence over a ready forward step", %{net: net} do
    marking =
      net
      |> start_order()
      |> deliver(net, {"stock-reserved", @reservation})
      |> Marking.put("address-approved", @order)
      |> Marking.put("deadline", %{})
      |> run(net)

    assert marking["ready-to-label"] == []
    assert marking["release-request"] == [@reservation]
    assert marking["corrected"] == []
  end

  test "an address refusal or deadline waits for a confirmed release", %{net: net} do
    reservation = {"stock-reserved", @reservation}

    for stop <- [{"address-refused", @order}, {"deadline", %{}}],
        [first, second] <- [[stop, reservation], [reservation, stop]] do
      marking = net |> start_order() |> deliver(net, first)
      assert marking["corrected"] == []
      assert marking["release-request"] == []

      marking = deliver(marking, net, second)
      assert marking["release-request"] == [@reservation]
      assert marking["corrected"] == []

      marking =
        marking
        |> deliver(net, {"address-approved", @order})
        |> deliver(net, {"release-confirmed", %{"reservation_id" => "other"}})

      assert marking["ready-to-label"] == []
      assert marking["corrected"] == []

      marking = deliver(marking, net, {"release-confirmed", @reservation})
      assert marking["corrected"] == [@reservation]
      assert marking["release-request"] == []
    end
  end

  defp start_order(net) do
    net |> Marking.initial() |> Marking.put("inbox", @order) |> run(net)
  end

  defp deliver(marking, net, {place, token}), do: marking |> Marking.put(place, token) |> run(net)

  defp run(marking, net) do
    {marking, _fired} = Marking.run(net, marking, [], 20)
    assert Marking.enabled(net, marking) == []
    marking
  end
end
