defmodule Actuator.ApiSpecs.DocumentCache do
  @moduledoc """
  Decoded OpenAPI documents by the SHA-256 of their source, in
  `:persistent_term`. A real provider document is tens of megabytes and
  YAML takes tens of seconds to read; it is read once per distinct source,
  not on every keystroke, run, page or catalog load. Bounded to `limit/0`
  entries, oldest out first.

  `:persistent_term` is chosen over ETS because a lookup does not copy the
  term; an insert or erase is rare (once per new source) and that is when
  the global scan it costs is acceptable.
  """

  @limit 8
  @index {__MODULE__, :index}

  @doc "How many documents are kept."
  @spec limit() :: pos_integer
  def limit, do: @limit

  @doc "The decoded document for `source`, computing it with `fun` on a miss. Only `{:ok, doc}` is kept."
  @spec fetch(String.t(), (-> {:ok, map} | {:error, term})) :: {:ok, map} | {:error, term}
  def fetch(source, fun) when is_binary(source) and is_function(fun, 0) do
    key = key(source)

    case :persistent_term.get(key, :miss) do
      :miss ->
        case fun.() do
          {:ok, doc} = ok ->
            put(key, doc)
            ok

          other ->
            other
        end

      doc ->
        {:ok, doc}
    end
  end

  @doc "Whether this source's document is held."
  @spec cached?(String.t()) :: boolean
  def cached?(source), do: :persistent_term.get(key(source), :miss) != :miss

  @doc "How many documents are held."
  @spec size() :: non_neg_integer
  def size, do: length(index())

  @doc "Drops every held document."
  @spec clear() :: :ok
  def clear do
    Enum.each(index(), &:persistent_term.erase/1)
    :persistent_term.erase(@index)
    :ok
  end

  defp key(source), do: {__MODULE__, :crypto.hash(:sha256, source)}

  defp index, do: :persistent_term.get(@index, [])

  # Newest first; beyond the limit the oldest is erased.
  defp put(key, doc) do
    :persistent_term.put(key, doc)
    {keep, drop} = Enum.split([key | List.delete(index(), key)], @limit)
    Enum.each(drop, &:persistent_term.erase/1)
    :persistent_term.put(@index, keep)
  end
end
