defmodule Actuator.CallersTest do
  use Actuator.DataCase, async: false

  import Actuator.TransducersFixtures
  alias Actuator.Callers

  test "a credential is issued once, authenticates its transducer only, and can be revoked" do
    t = transducer_fixture()
    other = transducer_fixture()
    {:ok, token, caller} = Callers.issue(t, "sentinel")
    assert byte_size(token) >= 40
    assert caller.token_hash == Base.encode16(:crypto.hash(:sha256, token), case: :lower)
    refute Map.has_key?(caller, :token) or inspect(caller) =~ token
    assert {:ok, %{name: "sentinel"}} = Callers.authenticate(token, t)
    assert :error = Callers.authenticate(token, other)
    assert :error = Callers.authenticate("nope", t)
    {:ok, _} = Callers.revoke(caller)
    assert :error = Callers.authenticate(token, t)
    assert [%{name: "sentinel", revoked_at: %DateTime{}}] = Callers.list(t)
  end

  test "re-issuing for a name replaces the token" do
    t = transducer_fixture()
    {:ok, first, _} = Callers.issue(t, "siem")
    {:ok, second, _} = Callers.issue(t, "siem")
    assert :error = Callers.authenticate(first, t)
    assert {:ok, _} = Callers.authenticate(second, t)
    assert length(Callers.list(t)) == 1
  end
end
