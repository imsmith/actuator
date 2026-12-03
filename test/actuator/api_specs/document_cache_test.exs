defmodule Actuator.ApiSpecs.DocumentCacheTest do
  use ExUnit.Case, async: false

  alias Actuator.ApiSpecs.{ApiSpec, DocumentCache}

  setup do
    DocumentCache.clear()
    :ok
  end

  test "a source is decoded once; the same bytes come back from the cache" do
    src = ~s({"openapi": "3.0.0", "paths": {"/a": {"get": {"operationId": "a"}}}})
    assert {:ok, doc} = ApiSpec.decode(src)
    assert DocumentCache.cached?(src)
    assert {:ok, ^doc} = ApiSpec.decode(src)
    assert DocumentCache.size() == 1
    assert {:ok, _} = ApiSpec.decode(src <> " ")
    assert DocumentCache.size() == 2
  end

  test "a failed decode is not cached" do
    assert {:error, _} = ApiSpec.decode("[1]")
    refute DocumentCache.cached?("[1]")
  end

  test "the cache holds a bounded number of documents, oldest out first" do
    for i <- 1..(DocumentCache.limit() + 2) do
      {:ok, _} = ApiSpec.decode(~s({"openapi": "3.0.0", "paths": {}, "info": {"n": #{i}}}))
    end

    assert DocumentCache.size() == DocumentCache.limit()
    refute DocumentCache.cached?(~s({"openapi": "3.0.0", "paths": {}, "info": {"n": 1}}))
  end
end
