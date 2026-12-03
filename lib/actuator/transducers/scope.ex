defmodule Actuator.Transducers.Scope do
  @moduledoc """
  Scope at the edge (PRD PR-06, decision S6-4): a change is sent only to a
  target whose before-state carries the version's policy label. The label is
  looked for anywhere in the snapshot: AWS tag values, Azure and GCP label
  values, Kubernetes label keys and values, or a bare list element.
  """

  @doc "True when a string equal to `label` occurs as a map value, a map key, or a list element anywhere in `before`."
  @spec carries?(term, String.t()) :: boolean
  def carries?(before, label) when is_binary(label), do: walk(before, label)

  defp walk(%{} = map, label),
    do: Enum.any?(map, fn {k, v} -> k == label or walk(v, label) end)

  defp walk(list, label) when is_list(list), do: Enum.any?(list, &walk(&1, label))
  defp walk(value, label) when is_binary(value), do: value == label
  defp walk(_other, _label), do: false
end
